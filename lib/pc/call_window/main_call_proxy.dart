import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../l10n/service_strings.dart';
import '../../services/chat_service.dart';
import '../multi_window/sub_window_manager_base.dart';
import '../multi_window/window_event_channel.dart';

/// PC 主窗口侧通话代理（仿 flutter-chat 的 MainAvEngineKitProxy，按本项目
/// LAN TCP 信令裁剪）。
///
/// 架构：真实的 WebRTC 引擎跑在通话子窗口 isolate，信令通道（ChatService
/// TCP）只在主窗口，双向经 [WindowEventChannel] 转发：
/// - 下行：callSignalStream → 'call.signal'（invite 且无通话窗时先建窗，
///   窗口 ready 前事件入队补发；已有通话窗时代回 bye/busy）
/// - 上行：'call.signal' → sendCallSignal；'call.log' → sendCallLogMessage
class MainCallWindowProxy extends SubWindowManagerBase {
  MainCallWindowProxy._();

  /// 主窗口侧单例（每个 isolate 一份，子窗口不用它）
  static final MainCallWindowProxy instance = MainCallWindowProxy._();

  ChatService? _chatService;
  StreamSubscription<Map<String, dynamic>>? _signalSub;

  /// 窗口 ready 前收到的信令事件队列（ready 后按序补发）
  final List<Map<String, dynamic>> _eventQueue = [];

  /// 下一次 createAndShow 用的业务参数（发起/来电各设置一次）
  Map<String, dynamic>? _nextArgs;

  /// 通话窗是否存在（UI 忙线判断）
  bool get callActive => windowId != null;

  // -------------------------------------------------------------- 安装

  /// 订阅信令流并注册跨窗口 handler（幂等；桌面端 ChatService init 后调用）
  void install(ChatService chatService) {
    if (_signalSub != null) return;
    _chatService = chatService;
    _signalSub = chatService.callSignalStream.listen(_onSignalEvent);
    installHandlers();
  }

  // -------------------------------------------------------------- 对外入口

  /// 桌面端发起通话：创建通话子窗口（子窗口 ready 后自动拨出）。
  /// 返回 null 表示窗口已创建，否则为错误提示文案。
  Future<String?> startCall(String peerDeviceId,
      {required bool audioOnly}) async {
    final chatService = _chatService;
    if (chatService == null) return trService('callServiceNotReady');
    // 窗口可能已被系统直接销毁而状态未清（如子窗口 Dart 未跑起来时
    // preventClose 未生效，红点直接关窗）：确认存活才真算忙线，
    // 已销毁则 ensureWindowAlive 内部清状态，继续走创建流程
    if (callActive && await ensureWindowAlive()) {
      return trService('callInProgress');
    }
    final online = chatService.getOnlineDevice(peerDeviceId);
    if (online == null) return trService('callPeerOffline');

    _nextArgs = {
      'mode': 'outgoing',
      'myDeviceId': chatService.myDeviceInfo.deviceId,
      'peerDeviceId': peerDeviceId,
      'peerName': online.displayName.isNotEmpty ? online.displayName : trService('user'),
      'audioOnly': audioOnly,
      'peerAvatarPath': chatService.avatarPathsSnapshot[peerDeviceId] ?? '',
    };
    if (await reuseExistingWindow()) return null;
    await createAndShow();
    return null;
  }

  // -------------------------------------------------------------- Manager 钩子

  @override
  String get windowKind => 'call';

  @override
  SubWindowReusePolicy get reusePolicy => SubWindowReusePolicy.recreate;

  @override
  Map<String, dynamic> createPayload() => {...?_nextArgs};

  @override
  Size initialWindowSize() => const Size(432, 768);

  @override
  Map<String, Future<dynamic> Function(dynamic)> get managerHandlers => {
        'call.signal': _handleSubSignal,
        'call.log': _handleSubCallLog,
      };

  @override
  Future<void> onSubWindowReady(int windowId) async {
    // 补发窗口 ready 前排队的信令（来电 invite 通常就在这里）
    final queued = [..._eventQueue];
    _eventQueue.clear();
    for (final event in queued) {
      await WindowEventChannel.invoke(windowId, 'call.signal', event);
    }
  }

  @override
  void onSubWindowClosed() {
    _eventQueue.clear();
    _nextArgs = null;
  }

  // -------------------------------------------------------------- 下行：主 → 子

  void _onSignalEvent(Map<String, dynamic> event) {
    final signalType = event['signalType'] as String?;

    if (signalType == 'invite') {
      if (callActive) {
        // 通话窗存在：代子窗口回忙（子窗口的 CallService 也有自己的忙线
        // 逻辑，这里是第二道防线——新 invite 属于别的 callId 时必须挡在窗外）。
        // 先校验窗口是否真的还活着：已被系统销毁而状态未清时不能误回忙线，
        // 清掉状态后重新走建窗流程。
        final from = event['fromDeviceId'] as String?;
        final callId = event['callId'] as String?;
        final chatService = _chatService;
        unawaited(() async {
          if (!await ensureWindowAlive()) {
            _onSignalEvent(event);
            return;
          }
          if (from != null && callId != null && chatService != null) {
            chatService.sendCallSignal(from, {
              'senderDeviceId': chatService.myDeviceInfo.deviceId,
              'callId': callId,
              'signalType': 'bye',
              'reason': 'busy',
            }).catchError((_) {});
          }
        }());
        return;
      }
      // 无通话窗：建窗（子窗口来电 UI），invite 入队等 ready 补发
      final from = event['fromDeviceId'] as String?;
      if (from == null) return;
      final chatService = _chatService!;
      final online = chatService.getOnlineDevice(from);
      _nextArgs = {
        'mode': 'incoming',
        'myDeviceId': chatService.myDeviceInfo.deviceId,
        'peerDeviceId': from,
        'peerName': online != null && online.displayName.isNotEmpty
            ? online.displayName
            : trService('user'),
        'audioOnly': event['audioOnly'] as bool? ?? true,
        'peerAvatarPath': chatService.avatarPathsSnapshot[from] ?? '',
      };
      _eventQueue.add(event);
      unawaited(() async {
        if (!await reuseExistingWindow()) {
          await createAndShow();
        }
      }());
      return;
    }

    // 其余信令（accept/bye/signal）直接转发，窗未 ready 时入队
    final id = windowId;
    if (id != null && windowReady) {
      unawaited(WindowEventChannel.invoke(id, 'call.signal', event));
    } else {
      _eventQueue.add(event);
    }
  }

  // -------------------------------------------------------------- 上行：子 → 主

  Future<dynamic> _handleSubSignal(dynamic args) async {
    final chatService = _chatService;
    if (chatService == null || args is! Map) return null;
    final peerDeviceId = args['peerDeviceId'] as String?;
    final metadata = args['metadata'];
    if (peerDeviceId == null || metadata is! Map) return null;
    await chatService.sendCallSignal(
      peerDeviceId,
      metadata.cast<String, dynamic>(),
    );
    return null;
  }

  Future<dynamic> _handleSubCallLog(dynamic args) async {
    final chatService = _chatService;
    if (chatService == null || args is! Map) return null;
    final peerDeviceId = args['peerDeviceId'] as String?;
    if (peerDeviceId == null) return null;
    await chatService.sendCallLogMessage(
      peerDeviceId,
      audioOnly: args['audioOnly'] as bool? ?? true,
      durationSec: args['durationSec'] as int? ?? 0,
      result: args['result'] as String? ?? 'failed',
    );
    return null;
  }
}
