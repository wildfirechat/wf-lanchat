import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../l10n/service_strings.dart';
import '../models/my_device_info.dart';
import '../models/online_device.dart';
import '../protocol/protocol.dart';
import '../utils/logger.dart';
import 'device_info_service.dart';
import 'identity_crypto.dart';

/// 信任决策：认证握手时对对端身份的检查结果（由 ChatService 判定）
enum TrustDecision { ok, blocked, mismatch }

/// 认证握手状态（未通过认证的 socket 不允许收发业务帧）
class _PendingAuth {
  final bool isInitiator;
  final List<int> myNonce;
  final List<int> myPublicKey;
  final Timer timer;

  /// 仅发起方：期望对端的 deviceId（防连到别的设备）
  final String? expectedDeviceId;

  /// 认证帧串行处理队列（信任检查/验签是异步的）
  Future<void> queue = Future.value();
  final Completer<bool> completer = Completer<bool>();

  List<int>? peerNonce;
  List<int>? peerPublicKey;
  String? peerDeviceId;
  String? peerDisplayName;

  _PendingAuth({
    required this.isInitiator,
    required this.myNonce,
    required this.myPublicKey,
    required this.timer,
    this.expectedDeviceId,
  });
}

/// TCP 连接管理服务
///
/// 连接建立后先完成认证握手（authHello/authHelloAck/authFinish）：
/// 双方交换长期公钥并用私钥对
/// transcript 签名互验，通过后才允许收发业务帧。
class TcpService {
  final _log = Logger('TcpService');
  final MyDeviceInfo myDeviceInfo;
  final DeviceInfoService deviceInfoService;

  /// 能力位：bit1 = 支持音视频通话
  static const int _caps = 2;

  ServerSocket? _server;
  final Map<String, Socket> _connections = {};
  final Map<Socket, FrameDecoder> _decoders = {};
  final Map<Socket, DateTime> _lastSeenAt = {};

  /// 认证进行中的 socket
  final Map<Socket, _PendingAuth> _pendingAuth = {};

  /// 正在发起认证的 deviceId（防并发重复连接）
  final Set<String> _pendingDeviceIds = {};

  /// 被屏蔽设备 ID 集合，由 ChatService 同步
  final Set<String> blockedDeviceIds = {};

  Timer? _heartbeatTimer;
  Timer? _cleanupTimer;

  static const Duration heartbeatInterval = Duration(seconds: 30);
  static const Duration connectionTimeout = Duration(seconds: 90);
  static const Duration _authTimeout = Duration(seconds: 5);

  /// 业务帧回调。
  ///
  /// 注意：[FrameDecoder] 会把一次 TCP 读取里能解出的帧连续派发出去，
  /// 本回调是同步调用、不会 await 返回值。因此上层若是 `async` 处理函数，
  /// 同一批帧会**并发**进入处理逻辑，处理方必须自行保证共享状态
  ///（例如文件分片的落盘写入）是并发安全的。
  final void Function(String deviceId, ProtocolFrame frame)? onFrameReceived;
  final void Function(OnlineDevice device)? onConnected;
  final void Function(String deviceId)? onDisconnected;

  /// 信任检查回调：认证握手时判定对端身份（blocked / mismatch / ok）
  final Future<TrustDecision> Function(String deviceId, List<int> publicKey)?
      onTrustCheck;

  /// 认证通过回调（TOFU：写入/更新信任 pin）
  final void Function(String deviceId, List<int> publicKey)? onAuthenticated;

  TcpService({
    required this.myDeviceInfo,
    required this.deviceInfoService,
    this.onFrameReceived,
    this.onConnected,
    this.onDisconnected,
    this.onTrustCheck,
    this.onAuthenticated,
  });

  int? get port => _server?.port;

  bool isConnected(String deviceId) => _connections.containsKey(deviceId);

  Future<void> start({int port = 0}) async {
    _log.i('start: binding TCP port ${port == 0 ? "random" : port}');
    _server = await ServerSocket.bind(InternetAddress.anyIPv4, port);
    _server!.listen(
      (socket) => unawaited(_handleIncomingConnection(socket)),
      // server socket 出错/结束时至少留日志：这种状态下无法再接收入站
      // 连接且无任何征兆，只能靠日志定位（恢复由生命周期重建负责）
      onError: (e) => _log.w('TCP server socket error: $e'),
      onDone: () => _log.w('TCP server socket closed (onDone)'),
    );
    _log.i('start: TCP server listening on port ${_server?.port}');

    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) => _sendHeartbeats());
    _cleanupTimer = Timer.periodic(heartbeatInterval, (_) => _cleanupStaleConnections());
  }

  /// 主动连接对端并发起认证握手；返回时认证已完成或已失败
  Future<void> connect(OnlineDevice device) async {
    if (blockedDeviceIds.contains(device.deviceId)) {
      _log.w('connect: ${device.deviceId} is blocked, refusing outbound connection');
      return;
    }
    if (_connections.containsKey(device.deviceId)) {
      _log.d('connect: already connected to ${device.deviceId}');
      return;
    }
    if (_pendingDeviceIds.contains(device.deviceId)) {
      _log.d('connect: auth already in progress to ${device.deviceId}');
      return;
    }

    _log.i('connect: connecting to ${device.deviceId} @ ${device.ip}:${device.port}');
    final Socket socket;
    try {
      socket = await Socket.connect(device.ip, device.port)
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      _log.w('connect: failed to connect ${device.deviceId} @ ${device.ip}:${device.port} ($e)');
      return;
    }

    final myPublicKey = await deviceInfoService.getPublicKeyBytes();
    final pending = _newPendingAuth(
      socket: socket,
      isInitiator: true,
      myPublicKey: myPublicKey,
      expectedDeviceId: device.deviceId,
    );
    _pendingDeviceIds.add(device.deviceId);

    socket.add(encodeFrame(buildAuthHelloFrame(
      deviceId: myDeviceInfo.deviceId,
      displayName: myDeviceInfo.displayName,
      publicKey: base64Encode(myPublicKey),
      nonce: base64Encode(pending.myNonce),
      caps: _caps,
    )));

    await pending.completer.future;
  }

  void send(String deviceId, ProtocolFrame frame) {
    final socket = _connections[deviceId];
    if (socket == null) {
      _log.w('send: no connection to $deviceId');
      return;
    }
    _log.d('send: to=$deviceId, type=${frame.type.name}, payload=${frame.payload.length}');
    socket.add(encodeFrame(frame));
  }

  /// 等待该连接上已 [send] 的数据全部交给内核（发送缓冲清空）。
  ///
  /// 用于大文件分片发送的流控：不 flush 的话所有分片会先堆在 Dart 侧
  /// 发送缓冲里，一个几十 MB 的文件等于再复制一份进内存。连接不存在时
  /// 抛 [StateError]，让调用方按发送失败处理（[send] 的做法只是记日志）。
  Future<void> flush(String deviceId) async {
    final socket = _connections[deviceId];
    if (socket == null) {
      throw StateError('flush: no connection to $deviceId');
    }
    await socket.flush();
  }

  /// 发送一帧并等待写入内核（大帧用，语义见 [flush]）
  Future<void> sendAndFlush(String deviceId, ProtocolFrame frame) async {
    final socket = _connections[deviceId];
    if (socket == null) {
      throw StateError('sendAndFlush: no connection to $deviceId');
    }
    _log.d('sendAndFlush: to=$deviceId, type=${frame.type.name}, payload=${frame.payload.length}');
    socket.add(encodeFrame(frame));
    await socket.flush();
  }

  /// 主动断开与某设备的连接
  void disconnect(String deviceId) {
    final socket = _connections.remove(deviceId);
    if (socket != null) {
      _log.i('disconnect: closing connection to $deviceId');
      _decoders.remove(socket);
      _lastSeenAt.remove(socket);
      socket.destroy();
      onDisconnected?.call(deviceId);
    }
  }

  Future<void> stop() async {
    _log.i('stop: closing TCP server and connections');
    _heartbeatTimer?.cancel();
    _cleanupTimer?.cancel();

    for (final socket in _pendingAuth.keys.toList()) {
      _failAuth(socket, 'service stop');
    }
    // 迭代副本：destroy 会同步触发断连回调，回调里会从 _connections 移除
    for (final socket in _connections.values.toList()) {
      socket.destroy();
    }
    _connections.clear();
    _decoders.clear();
    _lastSeenAt.clear();
    await _server?.close();
    _server = null;
  }

  // ---------------------------------------------------------------------------
  // 连接接入与认证握手
  // ---------------------------------------------------------------------------

  Future<void> _handleIncomingConnection(Socket socket) async {
    _log.i('incoming connection: ${socket.remoteAddress.address}:${socket.remotePort}');
    final myPublicKey = await deviceInfoService.getPublicKeyBytes();
    _newPendingAuth(socket: socket, isInitiator: false, myPublicKey: myPublicKey);
  }

  _PendingAuth _newPendingAuth({
    required Socket socket,
    required bool isInitiator,
    required List<int> myPublicKey,
    String? expectedDeviceId,
  }) {
    final pending = _PendingAuth(
      isInitiator: isInitiator,
      myNonce: _randomBytes(32),
      myPublicKey: myPublicKey,
      expectedDeviceId: expectedDeviceId,
      timer: Timer(_authTimeout, () => _failAuth(socket, 'auth timeout')),
    );
    _pendingAuth[socket] = pending;
    _decoders[socket] = FrameDecoder();
    _lastSeenAt[socket] = DateTime.now();

    socket.listen(
      (data) => _onSocketData(socket, data),
      onDone: () => _handleDisconnect(socket),
      onError: (_) => _handleDisconnect(socket),
      cancelOnError: true,
    );
    return pending;
  }

  Future<void> _handleAuthFrame(
    Socket socket,
    _PendingAuth pending,
    ProtocolFrame frame,
  ) async {
    try {
      if (pending.isInitiator && frame.type == MessageType.authHelloAck) {
        await _handleHelloAck(socket, pending, frame);
      } else if (!pending.isInitiator && frame.type == MessageType.authHello) {
        await _handleHello(socket, pending, frame);
      } else if (!pending.isInitiator && frame.type == MessageType.authFinish) {
        await _handleFinish(socket, pending, frame);
      } else {
        _failAuth(socket, 'unexpected frame ${frame.type.name} during auth');
      }
    } catch (e) {
      _failAuth(socket, '$e');
    }
  }

  /// 接收方处理 authHello：校验指纹与信任，回复签名应答
  Future<void> _handleHello(
    Socket socket,
    _PendingAuth pending,
    ProtocolFrame frame,
  ) async {
    final metadata = frame.metadata;
    final deviceId = metadata['deviceId'] as String?;
    final publicKeyB64 = metadata['publicKey'] as String?;
    final nonceB64 = metadata['nonce'] as String?;
    if (deviceId == null || publicKeyB64 == null || nonceB64 == null) {
      throw 'invalid authHello';
    }
    final publicKey = base64Decode(publicKeyB64);

    // deviceId 必须等于公钥指纹：伪造 deviceId 在这一步暴露
    if (deviceId != await identityFingerprint(publicKey)) {
      throw 'deviceId is not the public key fingerprint';
    }
    if (deviceId == myDeviceInfo.deviceId) {
      throw 'self connection rejected';
    }
    // 信任检查：blocked / 公钥与 pin 不一致（mismatch，UI 弹窗由 ChatService 发出）
    final decision = await _trustCheck(deviceId, publicKey);
    if (decision != TrustDecision.ok) {
      throw 'trust check failed: ${decision.name}';
    }

    pending.peerDeviceId = deviceId;
    pending.peerDisplayName = metadata['displayName'] as String? ?? trService('user');
    pending.peerPublicKey = publicKey;
    pending.peerNonce = base64Decode(nonceB64);

    final transcript = buildAuthTranscript(
      publicKeyA: publicKey,
      publicKeyB: pending.myPublicKey,
      nonceA: pending.peerNonce!,
      nonceB: pending.myNonce,
    );
    final signature = await deviceInfoService.sign(transcript);
    socket.add(encodeFrame(buildAuthHelloAckFrame(
      deviceId: myDeviceInfo.deviceId,
      displayName: myDeviceInfo.displayName,
      publicKey: base64Encode(pending.myPublicKey),
      nonce: base64Encode(pending.myNonce),
      signature: base64Encode(signature),
      caps: _caps,
    )));
  }

  /// 发起方处理 authHelloAck：验签后回 finish 并完成认证
  Future<void> _handleHelloAck(
    Socket socket,
    _PendingAuth pending,
    ProtocolFrame frame,
  ) async {
    final metadata = frame.metadata;
    final deviceId = metadata['deviceId'] as String?;
    final publicKeyB64 = metadata['publicKey'] as String?;
    final nonceB64 = metadata['nonce'] as String?;
    final signatureB64 = metadata['signature'] as String?;
    if (deviceId == null ||
        publicKeyB64 == null ||
        nonceB64 == null ||
        signatureB64 == null) {
      throw 'invalid authHelloAck';
    }
    final publicKey = base64Decode(publicKeyB64);

    if (deviceId != await identityFingerprint(publicKey)) {
      throw 'deviceId is not the public key fingerprint';
    }
    if (deviceId != pending.expectedDeviceId) {
      throw 'unexpected peer $deviceId (expected ${pending.expectedDeviceId})';
    }
    final decision = await _trustCheck(deviceId, publicKey);
    if (decision != TrustDecision.ok) {
      throw 'trust check failed: ${decision.name}';
    }

    final peerNonce = base64Decode(nonceB64);
    final transcript = buildAuthTranscript(
      publicKeyA: pending.myPublicKey,
      publicKeyB: publicKey,
      nonceA: pending.myNonce,
      nonceB: peerNonce,
    );
    if (!await identityVerify(publicKey, transcript, base64Decode(signatureB64))) {
      throw 'bad signature in authHelloAck';
    }

    // 用私钥对同一 transcript 签名，证明自己持有与 deviceId 对应的私钥
    final mySignature = await deviceInfoService.sign(transcript);
    socket.add(encodeFrame(
      buildAuthFinishFrame(signature: base64Encode(mySignature)),
    ));

    pending.peerDeviceId = deviceId;
    pending.peerDisplayName = metadata['displayName'] as String? ?? trService('user');
    pending.peerPublicKey = publicKey;
    pending.peerNonce = peerNonce;
    _completeAuth(socket, pending);
  }

  /// 接收方处理 authFinish：验签后完成认证
  Future<void> _handleFinish(
    Socket socket,
    _PendingAuth pending,
    ProtocolFrame frame,
  ) async {
    final signatureB64 = frame.metadata['signature'] as String?;
    if (signatureB64 == null ||
        pending.peerPublicKey == null ||
        pending.peerNonce == null) {
      throw 'invalid authFinish';
    }

    final transcript = buildAuthTranscript(
      publicKeyA: pending.peerPublicKey!,
      publicKeyB: pending.myPublicKey,
      nonceA: pending.peerNonce!,
      nonceB: pending.myNonce,
    );
    if (!await identityVerify(
      pending.peerPublicKey!,
      transcript,
      base64Decode(signatureB64),
    )) {
      throw 'bad signature in authFinish';
    }
    _completeAuth(socket, pending);
  }

  Future<TrustDecision> _trustCheck(String deviceId, List<int> publicKey) {
    final check = onTrustCheck;
    if (check == null) return Future.value(TrustDecision.ok);
    return check(deviceId, publicKey);
  }

  /// 认证通过：注册连接、通知上层（TOFU pin、已知设备、pending 重发）
  void _completeAuth(Socket socket, _PendingAuth pending) {
    final deviceId = pending.peerDeviceId!;
    pending.timer.cancel();
    _pendingAuth.remove(socket);
    _pendingDeviceIds.remove(deviceId);

    // 同 deviceId 已有连接：新连接替换旧连接（沿用原策略）
    final existing = _connections[deviceId];
    if (existing != null && existing != socket) {
      _log.i('_completeAuth: replacing existing socket for $deviceId');
      existing.destroy();
    }
    _connections[deviceId] = socket;
    if (!pending.completer.isCompleted) pending.completer.complete(true);

    _log.i('_completeAuth: $deviceId (${pending.peerDisplayName}) authenticated');
    onAuthenticated?.call(deviceId, pending.peerPublicKey!);
    onConnected?.call(OnlineDevice(
      deviceId: deviceId,
      displayName: pending.peerDisplayName ?? trService('user'),
      ip: socket.remoteAddress.address,
      port: socket.remotePort,
      lastSeenAt: DateTime.now(),
    ));
  }

  void _failAuth(Socket socket, String reason) {
    final pending = _pendingAuth.remove(socket);
    if (pending == null) return;
    _log.w('_failAuth: $reason (peer=${pending.expectedDeviceId ?? pending.peerDeviceId ?? "unknown"})');
    pending.timer.cancel();
    final id = pending.expectedDeviceId ?? pending.peerDeviceId;
    if (id != null) _pendingDeviceIds.remove(id);
    if (!pending.completer.isCompleted) pending.completer.complete(false);
    _decoders.remove(socket);
    _lastSeenAt.remove(socket);
    socket.destroy();
  }

  // ---------------------------------------------------------------------------
  // 帧收发
  // ---------------------------------------------------------------------------

  void _onSocketData(Socket socket, List<int> data) {
    _lastSeenAt[socket] = DateTime.now();

    final decoder = _decoders[socket];
    if (decoder == null) return;

    decoder.add(data);
    while (true) {
      final frame = decoder.decode();
      if (frame == null) break;
      _dispatchFrame(socket, frame);
    }
  }

  void _dispatchFrame(Socket socket, ProtocolFrame frame) {
    if (frame.type == MessageType.heartbeat) {
      _lastSeenAt[socket] = DateTime.now();
      return;
    }

    // 未通过认证的 socket 只接受认证帧；串行处理（信任检查/验签是异步的）
    final pending = _pendingAuth[socket];
    if (pending != null) {
      pending.queue = pending.queue.then(
        (_) => _handleAuthFrame(socket, pending, frame),
      );
      return;
    }

    final deviceId = _findDeviceIdBySocket(socket);
    if (deviceId != null) {
      onFrameReceived?.call(deviceId, frame);
    }
  }

  String? _findDeviceIdBySocket(Socket socket) {
    for (final entry in _connections.entries) {
      if (entry.value == socket) return entry.key;
    }
    return null;
  }

  void _handleDisconnect(Socket socket) {
    if (_pendingAuth.containsKey(socket)) {
      _failAuth(socket, 'disconnected during auth');
      return;
    }
    final deviceId = _findDeviceIdBySocket(socket);
    if (deviceId != null) {
      _log.i('_handleDisconnect: $deviceId');
      _connections.remove(deviceId);
      onDisconnected?.call(deviceId);
    }
    _decoders.remove(socket);
    _lastSeenAt.remove(socket);
    socket.destroy();
  }

  void _sendHeartbeats() {
    final frame = buildHeartbeatFrame();
    final encoded = encodeFrame(frame);

    for (final socket in _connections.values) {
      try {
        socket.add(encoded);
      } catch (e) {
        _log.w('_sendHeartbeats: failed to send heartbeat ($e)');
      }
    }
  }

  void _cleanupStaleConnections() {
    final now = DateTime.now();
    final toRemove = <Socket>[];

    for (final entry in _lastSeenAt.entries) {
      if (now.difference(entry.value) > connectionTimeout) {
        toRemove.add(entry.key);
      }
    }

    for (final socket in toRemove) {
      _log.i('_cleanupStaleConnections: disconnecting stale socket');
      _handleDisconnect(socket);
    }
  }

  List<int> _randomBytes(int length) {
    final random = Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }
}
