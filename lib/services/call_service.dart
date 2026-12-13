import 'dart:async';
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../l10n/service_strings.dart';
import '../models/turn_server.dart';
import '../platform/chat_permission_provider.dart';
import '../utils/call_log_format.dart';
import '../utils/ice_servers.dart';
import '../utils/logger.dart';
import 'chat_service.dart';
import 'settings_service.dart';

/// 通话状态机
enum CallStatus { idle, outgoing, incoming, connecting, connected }

/// 通话信令传输层：移动端/桌面主窗口走 [ChatService] 的 LAN TCP 通道，
/// PC 通话子窗口走跨窗口 IPC（见 lib/pc/call_window/）。
abstract class CallSignalingTransport {
  /// 收到的信令事件流（invite/accept/bye/signal）
  Stream<Map<String, dynamic>> get events;

  /// 发送信令（[metadata] 含 callId/signalType 等，发送方 id 由实现补齐）
  Future<void> send(String peerDeviceId, Map<String, dynamic> metadata);
}

/// 通话记录写入（主叫侧生成）：移动端直接走消息管线，
/// PC 子窗口发事件给主窗口代写。
abstract class CallLogSink {
  void writeCallLog(
    String peerDeviceId, {
    required bool audioOnly,
    required int durationSec,
    required String result,
  });
}

/// 对端信息查询（来电显示/发起前在线检查用）
abstract class CallPeerInfoProvider {
  String peerName(String deviceId);
  bool isOnline(String deviceId);
}

/// [CallSignalingTransport] 的 ChatService 默认实现（移动端/桌面主窗口）
class _ChatServiceSignaling implements CallSignalingTransport {
  final ChatService _chatService;
  _ChatServiceSignaling(this._chatService);

  @override
  Stream<Map<String, dynamic>> get events => _chatService.callSignalStream;

  @override
  Future<void> send(String peerDeviceId, Map<String, dynamic> metadata) {
    return _chatService.sendCallSignal(peerDeviceId, {
      'senderDeviceId': _chatService.myDeviceInfo.deviceId,
      ...metadata,
    });
  }
}

/// [CallLogSink] 的 ChatService 默认实现
class _ChatServiceCallLogSink implements CallLogSink {
  final ChatService _chatService;
  _ChatServiceCallLogSink(this._chatService);

  @override
  void writeCallLog(
    String peerDeviceId, {
    required bool audioOnly,
    required int durationSec,
    required String result,
  }) {
    unawaited(
      _chatService
          .sendCallLogMessage(
        peerDeviceId,
        audioOnly: audioOnly,
        durationSec: durationSec,
        result: result,
      )
          .catchError((e) =>
              Logger('CallService').w('sendCallLogMessage failed: $e')),
    );
  }
}

/// [CallPeerInfoProvider] 的 ChatService 默认实现
class _ChatServicePeerInfo implements CallPeerInfoProvider {
  final ChatService _chatService;
  _ChatServicePeerInfo(this._chatService);

  @override
  String peerName(String deviceId) {
    final online = _chatService.getOnlineDevice(deviceId);
    return online != null && online.displayName.isNotEmpty
        ? online.displayName
        : trService('user');
  }

  @override
  bool isOnline(String deviceId) =>
      _chatService.getOnlineDevice(deviceId) != null;
}

/// 通话结束原因（本地与远端 bye 共用）
class CallEndReason {
  static const hangup = 'hangup';
  static const reject = 'reject';
  static const busy = 'busy';
  static const timeout = 'timeout';
  static const error = 'error';
}

/// 通话界面所需的全部状态
class CallState {
  final CallStatus status;
  final String? callId;
  final String? peerDeviceId;
  final String peerName;
  final bool audioOnly;

  /// 是否本端发起的呼叫
  final bool isOutgoing;
  final bool isMicMuted;
  final bool isCameraOff;
  final bool isSpeakerOn;

  /// 接通时间（毫秒时间戳），未接通为 null
  final int? connectedAt;

  const CallState({
    this.status = CallStatus.idle,
    this.callId,
    this.peerDeviceId,
    this.peerName = '',
    this.audioOnly = false,
    this.isOutgoing = false,
    this.isMicMuted = false,
    this.isCameraOff = false,
    this.isSpeakerOn = false,
    this.connectedAt,
  });

  CallState copyWith({
    CallStatus? status,
    String? callId,
    String? peerDeviceId,
    String? peerName,
    bool? audioOnly,
    bool? isOutgoing,
    bool? isMicMuted,
    bool? isCameraOff,
    bool? isSpeakerOn,
    int? connectedAt,
  }) {
    return CallState(
      status: status ?? this.status,
      callId: callId ?? this.callId,
      peerDeviceId: peerDeviceId ?? this.peerDeviceId,
      peerName: peerName ?? this.peerName,
      audioOnly: audioOnly ?? this.audioOnly,
      isOutgoing: isOutgoing ?? this.isOutgoing,
      isMicMuted: isMicMuted ?? this.isMicMuted,
      isCameraOff: isCameraOff ?? this.isCameraOff,
      isSpeakerOn: isSpeakerOn ?? this.isSpeakerOn,
      connectedAt: connectedAt ?? this.connectedAt,
    );
  }
}

/// 一对一音视频通话服务
///
/// 精简自 flutter-chat 的 avenginekit：信令（invite/accept/bye/signal）走
/// [CallSignalingTransport]（默认 [ChatService] 的局域网 TCP 通道，PC 通话
/// 子窗口为跨窗口 IPC），媒体走 WebRTC 点对点直连（LAN 内无需 STUN/TURN）。
/// 主叫固定为 offer 方。
class CallService {
  final _log = Logger('CallService');
  final ChatService? _chatService;
  final ChatPermissionProvider _permissionProvider;
  final CallSignalingTransport _signaling;
  final CallLogSink _callLogSink;
  final CallPeerInfoProvider _peerInfo;
  final String? _myDeviceIdOverride;

  /// 呼叫未接通超时时间
  static const Duration _callTimeout = Duration(seconds: 60);

  CallState _state = const CallState();
  final _stateController = StreamController<CallState>.broadcast();

  RTCPeerConnection? _pc;
  MediaStream? _localStream;

  /// 对端 SDP 未设置前收到的 ICE candidate 暂存队列
  final List<RTCIceCandidate> _candidateQueue = [];
  bool _remoteDescriptionSet = false;

  Timer? _timeoutTimer;
  StreamSubscription<Map<String, dynamic>>? _signalSubscription;

  /// 视频渲染器，服务生命周期内复用（srcObject 随通话设置/清空）
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  bool _disposed = false;

  CallService({
    ChatService? chatService,
    required ChatPermissionProvider permissionProvider,
    CallSignalingTransport? signaling,
    CallLogSink? callLogSink,
    CallPeerInfoProvider? peerInfo,
    String? myDeviceId,
    Future<List<TurnServer>> Function()? turnServersLoader,
  })  : _chatService = chatService,
        _permissionProvider = permissionProvider,
        _signaling = signaling ?? _ChatServiceSignaling(chatService!),
        _callLogSink = callLogSink ?? _ChatServiceCallLogSink(chatService!),
        _peerInfo = peerInfo ?? _ChatServicePeerInfo(chatService!),
        _myDeviceIdOverride = myDeviceId,
        _turnServersLoader =
            turnServersLoader ?? SettingsService().getTurnServers;

  /// TURN/STUN 服务器来源（默认读设置；测试可注入）
  final Future<List<TurnServer>> Function() _turnServersLoader;

  CallState get state => _state;
  Stream<CallState> get callStateStream => _stateController.stream;

  bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  String get _myDeviceId =>
      _myDeviceIdOverride ?? _chatService!.myDeviceInfo.deviceId;

  /// 初始化渲染器并订阅信令流（需在 ChatService.init 之后调用）
  Future<void> init() async {
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _signalSubscription ??= _signaling.events.listen(_onSignalEvent);
    _log.i('init: call service ready');
  }

  /// 发起呼叫。返回 null 表示呼叫已发出，否则为错误提示文案。
  Future<String?> startCall(String peerDeviceId, {required bool audioOnly}) async {
    if (_state.status != CallStatus.idle) {
      _log.w('startCall: busy, status=${_state.status}');
      return trService('callInProgress');
    }

    if (!await _requestPermissions(audioOnly)) {
      return audioOnly
          ? trService('callNeedMic')
          : trService('callNeedCameraMic');
    }

    if (!_peerInfo.isOnline(peerDeviceId)) {
      _log.w('startCall: peer $peerDeviceId offline');
      return trService('callPeerOffline');
    }

    if (!await _setupLocalMedia(audioOnly)) {
      return trService('callNoMediaAccess');
    }

    final callId = '$_myDeviceId|${DateTime.now().millisecondsSinceEpoch}';
    _state = CallState(
      status: CallStatus.outgoing,
      callId: callId,
      peerDeviceId: peerDeviceId,
      peerName: _peerInfo.peerName(peerDeviceId),
      audioOnly: audioOnly,
      isOutgoing: true,
      isSpeakerOn: !audioOnly,
    );
    _emit();

    try {
      await _sendSignal(peerDeviceId, {
        'callId': callId,
        'signalType': 'invite',
        'audioOnly': audioOnly,
      });
    } catch (e) {
      _log.e('startCall: send invite failed', e);
      _endCall(CallEndReason.error);
      return trService('callConnectFailed');
    }

    _startTimeoutTimer();
    _log.i('startCall: callId=$callId, peer=$peerDeviceId, audioOnly=$audioOnly');
    return null;
  }

  /// 接听来电（被叫）
  Future<void> accept() async {
    if (_state.status != CallStatus.incoming) return;
    final peerDeviceId = _state.peerDeviceId!;
    final audioOnly = _state.audioOnly;

    if (!await _requestPermissions(audioOnly)) {
      _log.w('accept: permission denied');
      await _sendBye(peerDeviceId, CallEndReason.reject);
      _endCall(CallEndReason.error);
      return;
    }
    if (!await _setupLocalMedia(audioOnly)) {
      await _sendBye(peerDeviceId, CallEndReason.error);
      _endCall(CallEndReason.error);
      return;
    }
    if (!await _createPeerConnection()) {
      await _sendBye(peerDeviceId, CallEndReason.error);
      _endCall(CallEndReason.error);
      return;
    }

    _state = _state.copyWith(status: CallStatus.connecting);
    _emit();
    await _sendSignal(peerDeviceId, {
      'callId': _state.callId,
      'signalType': 'accept',
    });
    _log.i('accept: callId=${_state.callId}');
  }

  /// 拒接来电（被叫）
  Future<void> reject() async {
    if (_state.status != CallStatus.incoming) return;
    await _sendBye(_state.peerDeviceId!, CallEndReason.reject);
    _endCall(CallEndReason.reject);
  }

  /// 挂断（任意阶段）
  Future<void> hangup() async {
    if (_state.status == CallStatus.idle) return;
    await _sendBye(_state.peerDeviceId!, CallEndReason.hangup);
    _endCall(CallEndReason.hangup);
  }

  /// 静音/取消静音麦克风
  void toggleMic() {
    final stream = _localStream;
    if (stream == null) return;
    final muted = !_state.isMicMuted;
    for (final track in stream.getAudioTracks()) {
      track.enabled = !muted;
    }
    _state = _state.copyWith(isMicMuted: muted);
    _emit();
  }

  /// 关闭/开启摄像头
  void toggleCamera() {
    final stream = _localStream;
    if (stream == null) return;
    final off = !_state.isCameraOff;
    for (final track in stream.getVideoTracks()) {
      track.enabled = !off;
    }
    _state = _state.copyWith(isCameraOff: off);
    _emit();
  }

  /// 切换前后摄像头（移动端）
  Future<void> switchCamera() async {
    final stream = _localStream;
    if (stream == null || stream.getVideoTracks().isEmpty) return;
    try {
      await Helper.switchCamera(stream.getVideoTracks().first);
    } catch (e) {
      _log.e('switchCamera failed', e);
    }
  }

  /// 扬声器开关（移动端）
  void toggleSpeaker() {
    final on = !_state.isSpeakerOn;
    _applySpeaker(on);
    _state = _state.copyWith(isSpeakerOn: on);
    _emit();
  }

  // ---------------------------------------------------------------------------
  // 信令处理
  // ---------------------------------------------------------------------------

  void _onSignalEvent(Map<String, dynamic> event) {
    final from = event['fromDeviceId'] as String?;
    final callId = event['callId'] as String?;
    final signalType = event['signalType'] as String?;
    if (from == null || callId == null || signalType == null) return;
    _log.d('signal: from=$from, type=$signalType, callId=$callId');

    switch (signalType) {
      case 'invite':
        _onInvite(from, callId, event['audioOnly'] as bool? ?? true);
        break;
      case 'accept':
        if (_isCurrentCall(callId)) _onAccept();
        break;
      case 'bye':
        if (_isCurrentCall(callId)) {
          _endCall(event['reason'] as String? ?? CallEndReason.hangup);
        }
        break;
      case 'signal':
        if (_isCurrentCall(callId)) {
          _onSignalData(event['data'] as Map<String, dynamic>?);
        }
        break;
    }
  }

  bool _isCurrentCall(String callId) =>
      _state.status != CallStatus.idle && _state.callId == callId;

  Future<void> _onInvite(String from, String callId, bool audioOnly) async {
    if (_state.status != CallStatus.idle) {
      // 正在通话中，自动回忙
      _log.w('_onInvite: busy, reject $callId');
      try {
        await _sendSignal(from, {
          'callId': callId,
          'signalType': 'bye',
          'reason': CallEndReason.busy,
        });
      } catch (_) {/* 对端离线等情况忽略 */}
      return;
    }

    final online = _peerInfo.isOnline(from);
    _state = CallState(
      status: CallStatus.incoming,
      callId: callId,
      peerDeviceId: from,
      peerName: _peerInfo.peerName(from),
      audioOnly: audioOnly,
      isOutgoing: false,
      isSpeakerOn: !audioOnly,
    );
    _emit();
    _log.i('_onInvite: incoming call $callId from $from, audioOnly=$audioOnly, online=$online');
  }

  Future<void> _onAccept() async {
    if (_state.status != CallStatus.outgoing) return;
    _state = _state.copyWith(status: CallStatus.connecting);
    _emit();

    if (!await _createPeerConnection()) {
      await _sendBye(_state.peerDeviceId!, CallEndReason.error);
      _endCall(CallEndReason.error);
      return;
    }

    // 主叫固定为 offer 方
    try {
      final offer = await _pc!.createOffer();
      await _pc!.setLocalDescription(offer);
      await _sendSignal(_state.peerDeviceId!, {
        'callId': _state.callId,
        'signalType': 'signal',
        'data': {'type': offer.type, 'sdp': offer.sdp},
      });
      _log.i('_onAccept: offer sent');
    } catch (e) {
      _log.e('_onAccept: create/send offer failed', e);
      await _sendBye(_state.peerDeviceId!, CallEndReason.error);
      _endCall(CallEndReason.error);
    }
  }

  Future<void> _onSignalData(Map<String, dynamic>? data) async {
    if (data == null || _pc == null) return;
    final type = data['type'] as String?;

    try {
      if (type == 'offer') {
        await _pc!.setRemoteDescription(
          RTCSessionDescription(data['sdp'] as String?, 'offer'),
        );
        _remoteDescriptionSet = true;
        final answer = await _pc!.createAnswer();
        await _pc!.setLocalDescription(answer);
        await _sendSignal(_state.peerDeviceId!, {
          'callId': _state.callId,
          'signalType': 'signal',
          'data': {'type': answer.type, 'sdp': answer.sdp},
        });
        await _flushCandidateQueue();
        _log.i('_onSignalData: answer sent');
      } else if (type == 'answer') {
        await _pc!.setRemoteDescription(
          RTCSessionDescription(data['sdp'] as String?, 'answer'),
        );
        _remoteDescriptionSet = true;
        await _flushCandidateQueue();
        _log.i('_onSignalData: answer applied');
      } else if (type == 'candidate') {
        final candidate = RTCIceCandidate(
          data['candidate'] as String?,
          data['id'] as String?,
          data['label'] as int?,
        );
        if (_remoteDescriptionSet) {
          await _pc!.addCandidate(candidate);
        } else {
          _candidateQueue.add(candidate);
        }
      }
    } catch (e) {
      _log.e('_onSignalData: handle $type failed', e);
    }
  }

  // ---------------------------------------------------------------------------
  // WebRTC
  // ---------------------------------------------------------------------------

  Future<bool> _requestPermissions(bool audioOnly) async {
    final mic = await _permissionProvider.requestMicrophone();
    if (!mic) return false;
    if (!audioOnly) {
      return _permissionProvider.requestCamera();
    }
    return true;
  }

  Future<bool> _setupLocalMedia(bool audioOnly) async {
    try {
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': audioOnly
            ? false
            : {
                'facingMode': 'user',
                'width': 1280,
                'height': 720,
              },
      });
      _localStream = stream;
      localRenderer.srcObject = stream;
      return true;
    } catch (e) {
      _log.e('_setupLocalMedia failed', e);
      return false;
    }
  }

  Future<bool> _createPeerConnection() async {
    try {
      // ICE 服务器来自「设置 → 网络 → TURN 服务器」：局域网直连可不配置；
      // 跨网络通话需要 TURN 中继，配置后由 ICE 自动选择可用路径。
      List<TurnServer> turnServers = const [];
      try {
        turnServers = await _turnServersLoader();
      } catch (e) {
        _log.w('_createPeerConnection: read TURN servers failed ($e)，按无配置处理');
      }
      final iceServers = buildIceServers(turnServers);
      _log.i('_createPeerConnection: iceServers=${iceServers.length}');
      final pc = await createPeerConnection({
        'iceServers': iceServers,
        'sdpSemantics': 'unified-plan',
      });
      _pc = pc;
      _remoteDescriptionSet = false;
      _candidateQueue.clear();

      final stream = _localStream;
      if (stream != null) {
        for (final track in stream.getTracks()) {
          await pc.addTrack(track, stream);
        }
      }

      pc.onIceCandidate = (candidate) {
        if (candidate.candidate == null || candidate.candidate!.isEmpty) return;
        _sendSignal(_state.peerDeviceId!, {
          'callId': _state.callId,
          'signalType': 'signal',
          'data': {
            'type': 'candidate',
            'label': candidate.sdpMLineIndex,
            'id': candidate.sdpMid,
            'candidate': candidate.candidate,
          },
        }).catchError((e) => _log.w('send candidate failed: $e'));
      };

      pc.onTrack = (event) {
        if (event.streams.isNotEmpty) {
          remoteRenderer.srcObject = event.streams.first;
          _log.i('onTrack: remote stream bound');
        }
      };

      pc.onConnectionState = (state) {
        _log.i('onConnectionState: $state');
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          _onConnected();
        } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
          if (_state.status != CallStatus.idle) {
            _sendBye(_state.peerDeviceId!, CallEndReason.error);
            _endCall(CallEndReason.error);
          }
        }
      };
      return true;
    } catch (e) {
      _log.e('_createPeerConnection failed', e);
      return false;
    }
  }

  Future<void> _flushCandidateQueue() async {
    for (final candidate in _candidateQueue) {
      try {
        await _pc?.addCandidate(candidate);
      } catch (e) {
        _log.w('addCandidate failed: $e');
      }
    }
    _candidateQueue.clear();
  }

  void _onConnected() {
    if (_state.status == CallStatus.connected) return;
    _timeoutTimer?.cancel();
    _state = _state.copyWith(
      status: CallStatus.connected,
      connectedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _emit();
    // 视频通话默认开免提，语音通话默认听筒（桌面端跳过）
    _applySpeaker(_state.isSpeakerOn);
    _log.i('_onConnected: call connected');
  }

  void _applySpeaker(bool on) {
    if (!_isMobile) return;
    Helper.setSpeakerphoneOn(on).catchError(
      (e) => _log.w('setSpeakerphoneOn failed: $e'),
    );
  }

  // ---------------------------------------------------------------------------
  // 收尾
  // ---------------------------------------------------------------------------

  void _startTimeoutTimer() {
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(_callTimeout, () async {
      if (_state.status == CallStatus.outgoing ||
          _state.status == CallStatus.connecting) {
        _log.w('call timeout');
        await _sendBye(_state.peerDeviceId!, CallEndReason.timeout);
        _endCall(CallEndReason.timeout);
      }
    });
  }

  Future<void> _sendBye(String peerDeviceId, String reason) async {
    try {
      await _sendSignal(peerDeviceId, {
        'callId': _state.callId,
        'signalType': 'bye',
        'reason': reason,
      });
    } catch (e) {
      _log.w('send bye failed: $e');
    }
  }

  Future<void> _sendSignal(String peerDeviceId, Map<String, dynamic> metadata) {
    return _signaling.send(peerDeviceId, {
      'senderDeviceId': _myDeviceId,
      ...metadata,
    });
  }

  /// 本地收尾：释放媒体与连接、写通话记录、状态回 idle
  void _endCall(String reason) {
    if (_state.status == CallStatus.idle) return;
    _log.i('_endCall: reason=$reason, status=${_state.status}');
    _timeoutTimer?.cancel();

    _writeCallLog(reason);

    final pc = _pc;
    _pc = null;
    pc?.close();
    final stream = _localStream;
    _localStream = null;
    stream?.dispose();
    localRenderer.srcObject = null;
    remoteRenderer.srcObject = null;
    _candidateQueue.clear();
    _remoteDescriptionSet = false;

    _state = const CallState(status: CallStatus.idle);
    _emit();
  }

  void _writeCallLog(String reason) {
    final state = _state;
    // 被叫不在本地写记录：通话记录由主叫生成并通过消息管线同步过来，
    // 双方共享同一条记录（对端离线时主叫侧保持 pending，自动重试补发）。
    if (!state.isOutgoing) return;

    final peerDeviceId = state.peerDeviceId;
    if (peerDeviceId == null) return;

    final connectedAt = state.connectedAt;
    final int durationSec;
    final String result;
    if (connectedAt != null) {
      durationSec =
          (DateTime.now().millisecondsSinceEpoch - connectedAt) ~/ 1000;
      result = CallLogResult.completed;
    } else {
      durationSec = 0;
      result = switch (reason) {
        CallEndReason.reject => CallLogResult.rejected,
        CallEndReason.busy => CallLogResult.busy,
        CallEndReason.timeout => CallLogResult.timeout,
        CallEndReason.error => CallLogResult.failed,
        // 主叫在接通前主动挂断视为取消
        _ => CallLogResult.cancelled,
      };
    }

    unawaited(Future(() => _callLogSink.writeCallLog(
          peerDeviceId,
          audioOnly: state.audioOnly,
          durationSec: durationSec,
          result: result,
        )));
  }

  void _emit() {
    if (!_stateController.isClosed) _stateController.add(_state);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _signalSubscription?.cancel();
    _timeoutTimer?.cancel();
    await _pc?.close();
    _pc = null;
    await _localStream?.dispose();
    _localStream = null;
    await localRenderer.dispose();
    await remoteRenderer.dispose();
    await _stateController.close();
  }
}
