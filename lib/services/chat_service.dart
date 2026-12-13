import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

import '../l10n/service_strings.dart';
import '../models/my_device_info.dart';
import '../models/online_device.dart';
import '../protocol/protocol.dart';
import '../utils/call_log_format.dart';
import '../utils/conversation_preview.dart';
import '../utils/logger.dart';
import 'app_visibility_service.dart';
import 'avatar_service.dart';
import 'content_filter_service.dart';
import 'database.dart';
import 'device_info_service.dart';
import 'discovery_service.dart';
import 'file_storage_service.dart';
import 'file_transfer_progress.dart';
import 'file_transfer_state.dart';
import 'folder_archive_service.dart';
import 'notification_service.dart';
import 'settings_service.dart';
import 'taskbar_service.dart';
import 'tcp_service.dart';

/// 聊天核心服务
///
/// 组合设备信息、发现、TCP 连接、本地存储，提供上层可用的聊天接口。
class ChatService {
  final _log = Logger('ChatService');

  /// 需要随生命周期停启网络的平台（移动端）。
  /// 鸿蒙的 operatingSystem 为 'ohos'，Platform.isAndroid/isIOS 均为 false，
  /// 必须单独判断，否则退后台后系统挂起 socket，回前台永远不会重建，
  /// 表现为"互相发现不了、一直无法恢复"。
  bool get _isMobilePlatform =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.operatingSystem == 'ohos';
  final DeviceInfoService _deviceInfoService;
  final SettingsService _settingsService;
  final FileStorageService _fileStorageService;
  final AppDatabase _db;

  /// 文件分片大小：64KB
  static const int _chunkSize = 64 * 1024;

  /// 超过 1MB 的文件使用分片传输
  static const int _chunkThreshold = 1 * 1024 * 1024;

  /// 分片发送时累计到该字节数就 flush：给发送缓冲设上限，
  /// 又不至于每 64KB 都做一次系统调用
  static const int _flushThreshold = 1 * 1024 * 1024;

  /// 接收中的分片文件传输
  final Map<String, IncomingFileTransfer> _incomingTransfers = {};

  /// 正在接收的文件夹消息（清单已到，子文件按 transferId 逐个落盘）
  final Map<String, _IncomingFolder> _incomingFolders = {};

  /// 待确认的文件接收请求（关闭"自动接收文件"后）：messageId -> 确认结果
  final Map<String, Completer<bool>> _pendingFileRequests = {};

  /// 发送端等待 fileAck（接收方确认后才发分片）：true=接受，false=拒收
  final Map<String, Completer<bool>> _fileAckCompleters = {};

  /// 文件接收确认请求流：UI 监听弹"接收/拒绝"对话框
  StreamController<FileReceiveRequest>? _fileRequestController;
  Stream<FileReceiveRequest> get fileRequestStream =>
      _fileRequestController!.stream;

  late final MyDeviceInfo _myDeviceInfo;
  late final TcpService _tcpService;
  late final DiscoveryService _discoveryService;

  StreamController<List<OnlineDevice>>? _onlineDevicesController;
  Stream<List<OnlineDevice>> get onlineDevicesStream =>
      _onlineDevicesController!.stream;

  StreamController<FileTransferProgress>? _transferProgressController;
  Stream<FileTransferProgress> get transferProgressStream =>
      _transferProgressController!.stream;

  StreamController<Set<String>>? _mutedConversationsController;
  Stream<Set<String>> get mutedConversationsStream =>
      _mutedConversationsController!.stream;

  StreamController<Set<String>>? _blockedDevicesController;
  Stream<Set<String>> get blockedDevicesStream =>
      _blockedDevicesController!.stream;

  /// 音视频通话信令流，元素为 `{fromDeviceId, metadata}`，信令不持久化
  StreamController<Map<String, dynamic>>? _callSignalController;
  Stream<Map<String, dynamic>> get callSignalStream =>
      _callSignalController!.stream;

  /// 群聊事件流（0x70 段帧），元素为
  /// `{fromDeviceId, frameType, ...metadata, payload?}`，不落库不通知，
  /// 由 GroupService 订阅消费（模式同 [callSignalStream]）
  StreamController<Map<String, dynamic>>? _groupEventController;
  Stream<Map<String, dynamic>> get groupEventStream =>
      _groupEventController!.stream;

  /// 身份异常事件流：已信任设备的握手公钥与本地信任 pin 不一致
  StreamController<IdentityAlert>? _identityAlertController;
  Stream<IdentityAlert> get identityAlertStream =>
      _identityAlertController!.stream;

  /// "正在输入"事件流：收到 typing 帧为 true，收到对方任何消息为 false
  StreamController<TypingEvent>? _typingController;
  Stream<TypingEvent> get typingStream => _typingController!.stream;

  /// 头像缓存：deviceId -> (已同步版本, 本地文件路径)，本机也在其中（key 为自己的 deviceId）
  final AvatarService _avatarService = AvatarService();
  final Map<String, (int, String)> _peerAvatars = {};

  /// 头像拉取调度定时器（按设备去重，随机延迟防惊群）
  final Map<String, Timer> _avatarPullTimers = {};
  final Random _avatarRandom = Random();

  /// 头像路径表快照流：deviceId -> 本地文件路径，头像同步/更换后整体刷新
  StreamController<Map<String, String>>? _avatarPathsController;
  Stream<Map<String, String>> get avatarPathsStream =>
      _avatarPathsController!.stream;

  /// 已告警过的身份异常（deviceId|publicKey），防每次重连尝试都弹窗
  final Set<String> _alertedMismatches = {};

  /// 内存中的被屏蔽设备集合
  final Set<String> _blockedDeviceIds = {};

  /// 自动重试定时器
  Timer? _retryTimer;
  static const Duration _retryInterval = Duration(seconds: 10);

  /// init 完成时刻：用于识别"首次启动权限弹窗窗口"。
  /// iOS 首次安装时，本地网络/通知权限弹窗会让 app 短暂 inactive，
  /// 用户授权后 resumed；若 socket 是在授权前创建的，iOS 不会授予其
  /// 局域网访问权（权限按连接检查），导致首次安装后无法发现设备。
  DateTime? _initCompletedAt;
  bool _pendingRebuild = false;
  static const Duration _permissionWindow = Duration(seconds: 8);
  static const int _maxRetryCount = 3;

  /// 网络活动是否处于运行状态（移动端后台/前台切换的幂等守卫）
  bool _networkActive = false;

  /// 当前正在前台查看的会话 ID，用于抑制未读计数和通知
  String? _currentConversationId;

  /// 应用前台状态订阅：窗口从托盘/最小化恢复时把当前会话补记为已读
  StreamSubscription<bool>? _visibilitySubscription;

  MyDeviceInfo get myDeviceInfo => _myDeviceInfo;

  SettingsService get settingsService => _settingsService;

  ChatService({
    required DeviceInfoService deviceInfoService,
    required SettingsService settingsService,
    required FileStorageService fileStorageService,
    required AppDatabase db,
  })  : _deviceInfoService = deviceInfoService,
        _settingsService = settingsService,
        _fileStorageService = fileStorageService,
        _db = db;

  /// 初始化：获取本机信息、启动 TCP 和发现服务
  Future<void> init() async {
    _myDeviceInfo = await _deviceInfoService.getMyDeviceInfo();
    _log.i('init: deviceId=${_myDeviceInfo.deviceId}, displayName=${_myDeviceInfo.displayName}');

    final tcpPort = await _settingsService.getTcpPort();
    final udpPort = await _settingsService.getUdpPort();
    _log.i('init: tcpPort=$tcpPort, udpPort=$udpPort');

    // 重置首次启动权限窗口状态：restart()（改端口等）会重新走 init，
    // 避免残留旧标记导致多余的网络栈重建。
    _initCompletedAt = null;
    _pendingRebuild = false;

    _onlineDevicesController ??= StreamController<List<OnlineDevice>>.broadcast();
    _transferProgressController ??= StreamController<FileTransferProgress>.broadcast();
    _mutedConversationsController ??= StreamController<Set<String>>.broadcast();
    _blockedDevicesController ??= StreamController<Set<String>>.broadcast();
    _callSignalController ??= StreamController<Map<String, dynamic>>.broadcast();
    _groupEventController ??= StreamController<Map<String, dynamic>>.broadcast();
    _identityAlertController ??= StreamController<IdentityAlert>.broadcast();
    _typingController ??= StreamController<TypingEvent>.broadcast();
    _avatarPathsController ??= StreamController<Map<String, String>>.broadcast();
    _fileRequestController ??= StreamController<FileReceiveRequest>.broadcast();

    // 扫描头像缓存目录，重建"各设备已同步到哪个版本"；本机头像也入表
    _peerAvatars
      ..clear()
      ..addAll(await _avatarService.scanPeerAvatars());
    final selfAvatarPath = await _avatarService.selfAvatarPath();
    if (selfAvatarPath != null) {
      _peerAvatars[_myDeviceInfo.deviceId] =
          (_myDeviceInfo.avatarVersion, selfAvatarPath);
    }
    _notifyAvatarPaths();

    // iOS 重装/升级后应用容器路径变化，DB 里的媒体绝对路径会失效，
    // 启动时按当前文件根目录重定位修复
    await _repairMediaFilePaths();

    _visibilitySubscription ??= AppVisibilityService.instance.foregroundStream
        .listen((foreground) {
      if (foreground) unawaited(_onAppForeground());
    });

    await NotificationService().init();
    _log.i('init: notification service initialized');

    final permissionGranted = await NotificationService().requestPermission();
    _log.i('init: notification permission=$permissionGranted');

    // Android 本地网络保护（LNP）：Android 16 可选开启、Android 17（target 37）
    // 起强制。UDP 广播收发属于被管控的本地网络流量，未授权时 socket 报 EPERM，
    // 表现为设备互相发现不了。必须在启动发现/TCP 服务前请求。
    // NEARBY_WIFI_DEVICES 与 ACCESS_LOCAL_NETWORK 同属 NEARBY_DEVICES 组，
    // 授权其一即覆盖同组；旧系统无此权限，status 直接视为已授权。
    if (Platform.isAndroid) {
      try {
        var nearbyStatus = await Permission.nearbyWifiDevices.status;
        if (nearbyStatus.isDenied) {
          nearbyStatus = await Permission.nearbyWifiDevices.request();
        }
        _log.i('init: nearbyWifiDevices(local network) permission=$nearbyStatus');
      } catch (e) {
        _log.w('init: request nearbyWifiDevices failed: $e');
      }
    }

    final mutedConversations = await _settingsService.getMutedConversations();
    _mutedConversationsController?.add(mutedConversations);
    _log.i('init: mutedConversations=${mutedConversations.length}');

    final blockedDevices = await _settingsService.getBlockedDevices();
    _blockedDeviceIds.addAll(blockedDevices);
    _blockedDevicesController?.add({..._blockedDeviceIds});
    _log.i('init: blockedDevices=${_blockedDeviceIds.length}');

    _tcpService = TcpService(
      myDeviceInfo: _myDeviceInfo,
      deviceInfoService: _deviceInfoService,
      onFrameReceived: _onFrameReceived,
      onConnected: _onConnected,
      onDisconnected: _onDisconnected,
      onTrustCheck: _onTrustCheck,
      onAuthenticated: _onAuthenticated,
    );
    _tcpService.blockedDeviceIds.addAll(_blockedDeviceIds);
    await _tcpService.start(port: tcpPort);
    _log.i('init: TCP server started on port ${_tcpService.port}');

    _discoveryService = DiscoveryService(
      myDeviceInfo: _myDeviceInfo,
      tcpPort: _tcpService.port!,
      broadcastPort: udpPort,
      onDeviceFound: _onDeviceFound,
      onDeviceLost: _onDeviceLost,
    );
    await _discoveryService.start();
    _log.i('init: discovery service started on UDP port $udpPort');

    _retryTimer = Timer.periodic(_retryInterval, (_) => _retryFailedMessages());
    _log.i('init: retry timer started, interval=${_retryInterval.inSeconds}s');
    unawaited(_retryFailedMessages());
    _networkActive = true;
    _initCompletedAt = DateTime.now();
    // 注意：init 期间若被权限弹窗打断（onAppInactive/onAppPaused 置了
    // _pendingRebuild），这里**不**重建——弹窗可能还开着，此刻重建的 socket
    // 仍是授权前创建的。统一交给弹窗结束后的 onAppResumed 重建，保证 socket
    // 创建于授权之后（iOS 本地网络权限按连接检查）。
    _log.i('init: done, networkActive=$_networkActive, pendingRebuild=$_pendingRebuild');
  }

  /// 重启服务（修改端口后调用）
  Future<void> restart() async {
    _log.i('restart: restarting services');
    await dispose();
    await init();
  }

  /// 发送音视频通话信令（不持久化）
  ///
  /// [metadata] 由 [buildCallSignalFrame] 的同名参数组成，这里直接透传。
  /// 对端不在线或连接失败时抛 [StateError]，由 CallService 捕获并结束通话。
  Future<void> sendCallSignal(
    String targetDeviceId,
    Map<String, dynamic> metadata,
  ) async {
    final online = _getOnlineDevice(targetDeviceId);
    if (online == null) {
      _log.w('sendCallSignal: target $targetDeviceId offline');
      throw StateError('peer offline');
    }
    await _tcpService.connect(online);
    if (!_tcpService.isConnected(online.deviceId)) {
      _log.w('sendCallSignal: failed to connect to $targetDeviceId');
      throw StateError('failed to connect to peer');
    }
    _tcpService.send(
      targetDeviceId,
      ProtocolFrame(type: MessageType.callSignal, metadata: metadata),
    );
    _log.d('sendCallSignal: to=$targetDeviceId, type=${metadata['signalType']}');
  }

  /// 发送群聊帧（0x70 段）。群聊语义由 GroupService 处理，这里只做传输：
  /// 查在线 → 建连 → 发送。对端不在线或连接失败时抛 [StateError]。
  Future<void> sendGroupFrame(
    String targetDeviceId,
    ProtocolFrame frame,
  ) async {
    final online = _getOnlineDevice(targetDeviceId);
    if (online == null) {
      _log.w('sendGroupFrame: target $targetDeviceId offline');
      throw StateError('peer offline');
    }
    await _tcpService.connect(online);
    if (!_tcpService.isConnected(online.deviceId)) {
      _log.w('sendGroupFrame: failed to connect to $targetDeviceId');
      throw StateError('failed to connect to peer');
    }
    if (frame.payload.length > _chunkThreshold) {
      // 群媒体是单帧整包（帧上限 50MB）：大帧也要等写入内核，
      // 既限制发送缓冲峰值，也让半开连接在这里暴露成发送失败
      await _tcpService.sendAndFlush(targetDeviceId, frame);
    } else {
      _tcpService.send(targetDeviceId, frame);
    }
    _log.d('sendGroupFrame: to=$targetDeviceId, type=${frame.type.name}, '
        'payload=${frame.payload.length}');
  }

  /// 发送"正在输入"瞬态事件。不落库、不回执、失败静默；
  /// 仅在 TCP 已连接时发送（没连接说明对方大概率不在聊天页，不值得为此建连）。
  void sendTyping(String targetDeviceId) {
    if (!_tcpService.isConnected(targetDeviceId)) return;
    _tcpService.send(
      targetDeviceId,
      buildTypingFrame(senderDeviceId: _myDeviceInfo.deviceId),
    );
  }

  // ---------- 头像 ----------

  /// 发现对方头像版本变新时调度一次拉取：随机延迟 0~30s（防惊群），
  /// 同一设备只挂一个定时器。未连接则放弃，下一轮广播会重新调度。
  void _maybeScheduleAvatarPull(OnlineDevice device) {
    final synced = _peerAvatars[device.deviceId]?.$1 ?? 0;
    if (device.avatarVersion <= synced) return;
    if (_avatarPullTimers.containsKey(device.deviceId)) return;

    final delay = Duration(seconds: _avatarRandom.nextInt(31));
    _log.d('_maybeScheduleAvatarPull: ${device.deviceId} v$synced->v${device.avatarVersion}, delay=${delay.inSeconds}s');
    _avatarPullTimers[device.deviceId] = Timer(delay, () {
      _avatarPullTimers.remove(device.deviceId);
      if (!_tcpService.isConnected(device.deviceId)) return;
      _tcpService.send(
        device.deviceId,
        buildAvatarRequestFrame(senderDeviceId: _myDeviceInfo.deviceId),
      );
    });
  }

  /// 对端索取本机头像：回 avatarData（未设置头像则回 cleared）
  Future<void> _handleAvatarRequest(String deviceId) async {
    final bytes = await _avatarService.readSelfAvatar();
    _tcpService.send(
      deviceId,
      buildAvatarDataFrame(
        senderDeviceId: _myDeviceInfo.deviceId,
        avatarVersion: _myDeviceInfo.avatarVersion,
        avatarBytes: bytes,
        cleared: bytes == null,
      ),
    );
    _log.d('_handleAvatarRequest: to=$deviceId, hasAvatar=${bytes != null}');
  }

  /// 收到对端头像：版本比本地新才落盘；cleared 则清掉缓存。
  /// 失败不记录版本——下轮广播发现版本差会重新拉取。
  Future<void> _handleAvatarData(String deviceId, ProtocolFrame frame) async {
    final version = frame.metadata['avatarVersion'] as int?;
    if (version == null) return;
    final synced = _peerAvatars[deviceId]?.$1 ?? 0;
    if (version <= synced) return;

    if (frame.metadata['cleared'] == true || frame.payload.isEmpty) {
      await _avatarService.clearPeerAvatar(deviceId);
      _peerAvatars[deviceId] = (version, '');
      // 空路径表示"已确认对方无头像"，UI 回退字母头像
      _notifyAvatarPaths();
      _log.i('_handleAvatarData: $deviceId cleared avatar, v$version');
      return;
    }

    final path =
        await _avatarService.savePeerAvatar(deviceId, version, frame.payload);
    _peerAvatars[deviceId] = (version, path);
    _notifyAvatarPaths();
    _log.i('_handleAvatarData: $deviceId v$version -> $path');
  }

  /// 头像路径表推送给 UI（deviceId -> 文件路径；无头像的设备不在表内）
  void _notifyAvatarPaths() {
    _avatarPathsController?.add(avatarPathsSnapshot);
  }

  /// 当前头像路径表快照（provider 首发用：broadcast 流不重放历史事件，
  /// 晚订阅的 UI 需要先拿到当前状态，否则重启后头像不显示）
  Map<String, String> get avatarPathsSnapshot {
    final snapshot = <String, String>{};
    for (final entry in _peerAvatars.entries) {
      if (entry.value.$2.isNotEmpty) snapshot[entry.key] = entry.value.$2;
    }
    return snapshot;
  }

  /// 设置本机头像（[compressedPath] 为已压缩的 256px JPEG），
  /// 版本号 +1 并立即广播，让对端感知后随机延迟来拉取。
  Future<void> setMyAvatar(String compressedPath) async {
    final bytes = await File(compressedPath).readAsBytes();
    final path = await _avatarService.saveSelfAvatar(bytes);
    _myDeviceInfo.avatarVersion++;
    await _deviceInfoService.setAvatarVersion(_myDeviceInfo.avatarVersion);
    _peerAvatars[_myDeviceInfo.deviceId] =
        (_myDeviceInfo.avatarVersion, path);
    _notifyAvatarPaths();
    await _discoveryService.broadcastNow();
    _log.i('setMyAvatar: v${_myDeviceInfo.avatarVersion}');
  }

  /// 清除本机头像：版本号同样 +1，对端拉到 cleared 后清掉缓存
  Future<void> clearMyAvatar() async {
    await _avatarService.clearSelfAvatar();
    _myDeviceInfo.avatarVersion++;
    await _deviceInfoService.setAvatarVersion(_myDeviceInfo.avatarVersion);
    _peerAvatars[_myDeviceInfo.deviceId] =
        (_myDeviceInfo.avatarVersion, '');
    _notifyAvatarPaths();
    await _discoveryService.broadcastNow();
    _log.i('clearMyAvatar: v${_myDeviceInfo.avatarVersion}');
  }

  /// 应用退到后台（仅移动端）：主动广播下线通知，然后停掉所有网络活动
  /// （重试定时器 / UDP 发现 / TCP 服务与连接），不给系统留半死的 socket。
  Future<void> onAppPaused() async {
    if (!_isMobilePlatform) return;
    // init 尚未完成时退后台（首次安装权限弹窗在旧版 iOS 可能触发 paused
    // 而非 inactive）：标记等待重建，但不停止网络——init 尾部记录完成时刻，
    // 弹窗结束后的 resumed 会统一重建。
    if (!_networkActive) {
      _pendingRebuild = true;
      return;
    }
    _networkActive = false;
    _log.i('onAppPaused: announcing offline & stopping network');
    _retryTimer?.cancel();
    _retryTimer = null;
    // stop() 内部会先发 3 次下线广播，再关 socket 和定时器、清空在线表
    _discoveryService.stop();
    await _tcpService.stop();
    // 广播去抖快照一并清掉：恢复时每台设备都会重新走"发现"全流程，
    // UI 的在线列表随广播重新收敛
    _seenDevices.clear();
    _notifyOnlineDevices();
  }

  /// 应用回前台（仅移动端）：重新监听 TCP 端口、重启 UDP 发现并广播上线。
  /// TCP 端口配置为随机时会拿到新端口，随上线广播通告给对端。
  Future<void> onAppResumed() async {
    if (!_isMobilePlatform) return;
    // 首次启动权限弹窗打断（onAppInactive/onAppPaused 置位）：用户此刻已
    // 授权，重建网络栈，确保 socket 创建于授权之后。
    if (_pendingRebuild) {
      _pendingRebuild = false;
      _log.i('onAppResumed: permission granted, rebuilding network stack');
      await _restartNetworkStack();
      return;
    }
    if (_networkActive) return;
    _log.i('onAppResumed: restarting network');
    await _restartNetworkStack();
  }

  /// 应用进入非活跃状态（iOS/Android 系统权限弹窗出现时触发）。
  /// 若是首次启动（init 刚完成的短窗口内），标记"需要重建网络栈"：
  /// iOS 本地网络权限弹窗出现时 socket 尚未获得局域网访问权，
  /// 必须等用户授权、app 回前台后重建，否则首次安装无法发现设备。
  void onAppInactive() {
    if (!_isMobilePlatform) return;
    if (_pendingRebuild) return;
    final completedAt = _initCompletedAt;
    if (completedAt == null) {
      // init 还没完成：置位，等 init 尾部记录完成时刻 + 后续 resumed 处理
      _pendingRebuild = true;
      return;
    }
    if (DateTime.now().difference(completedAt) <= _permissionWindow) {
      _log.i('onAppInactive: within permission window, will rebuild on resume');
      _pendingRebuild = true;
    }
  }

  /// 重建网络栈：停掉旧 TCP/UDP（含下线广播），重新绑定并广播上线。
  /// 用于权限授予后 / 后台恢复等场景，确保 socket 创建于权限有效之后。
  Future<void> _restartNetworkStack() async {
    // stop 内部会先发 3 次下线广播，再关 socket 和定时器
    _discoveryService.stop();
    await _tcpService.stop();
    _seenDevices.clear();
    _notifyOnlineDevices();
    final tcpPort = await _settingsService.getTcpPort();
    await _tcpService.start(port: tcpPort);
    _log.i('_restartNetworkStack: TCP server restarted on port ${_tcpService.port}');
    _discoveryService.tcpPort = _tcpService.port!;
    await _discoveryService.start();
    _retryTimer ??= Timer.periodic(_retryInterval, (_) => _retryFailedMessages());
    _networkActive = true;
    _log.i('_restartNetworkStack: network rebuilt');
  }

  /// 发送通话记录消息（主叫在通话结束后调用）
  ///
  /// 与文本消息同管线：本地入库 pending → 连接发送 → 失败重试，
  /// 对端不在线时保持 pending，由自动重试/手动重发兜底。
  /// [result] 见 [CallLogResult]。
  Future<void> sendCallLogMessage(
    String peerDeviceId, {
    required bool audioOnly,
    required int durationSec,
    required String result,
  }) async {
    final messageId = const Uuid().v4();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    _log.i('sendCallLogMessage: peer=$peerDeviceId, result=$result, duration=${durationSec}s');

    await _db.insertMessage(MessagesCompanion(
      id: Value(messageId),
      conversationId: Value(peerDeviceId),
      senderDeviceId: Value(_myDeviceInfo.deviceId),
      isMe: const Value(true),
      type: const Value('call'),
      content: Value(encodeCallLogContent(
        audioOnly: audioOnly,
        durationSec: durationSec,
        result: result,
      )),
      status: const Value('pending'),
      timestamp: Value(timestamp),
    ));

    await _updateConversationPreview(
      peerDeviceId,
      previewMarkerCall(
        audioOnly: audioOnly,
        durationSec: durationSec,
        result: result,
        isMe: true,
      ),
      timestamp,
    );

    final online = _getOnlineDevice(peerDeviceId);
    if (online == null) {
      _log.w('sendCallLogMessage: peer $peerDeviceId offline, message pending');
      return;
    }

    try {
      await _tcpService.connect(online);
      if (!_tcpService.isConnected(online.deviceId)) {
        throw StateError('failed to connect to ${online.deviceId}');
      }
      _tcpService.send(
        peerDeviceId,
        buildCallLogFrame(
          messageId: messageId,
          senderDeviceId: _myDeviceInfo.deviceId,
          timestamp: timestamp,
          audioOnly: audioOnly,
          durationSec: durationSec,
          result: result,
        ),
      );
      await _db.updateMessageStatus(messageId, 'sent');
    } catch (e) {
      _log.e('sendCallLogMessage: failed to send $messageId', e);
      await _db.incrementMessageRetryCount(messageId);
      await _db.updateMessageStatus(messageId, 'failed');
    }
  }

  /// 发送文本消息
  Future<void> sendTextMessage(
    String targetDeviceId,
    String text, {
    String? replyToMessageId,
  }) async {
    final messageId = const Uuid().v4();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    _log.i('sendTextMessage: target=$targetDeviceId, messageId=$messageId, replyTo=$replyToMessageId');

    await _db.insertMessage(MessagesCompanion(
      id: Value(messageId),
      conversationId: Value(targetDeviceId),
      senderDeviceId: Value(_myDeviceInfo.deviceId),
      isMe: const Value(true),
      type: const Value('text'),
      content: Value(text),
      replyToMessageId: Value(replyToMessageId),
      status: const Value('pending'),
      timestamp: Value(timestamp),
    ));

    await _updateConversationPreview(targetDeviceId, text, timestamp);

    if (isDeviceBlocked(targetDeviceId)) {
      _log.w('sendTextMessage: target $targetDeviceId is blocked, messageId=$messageId failed');
      await _db.updateMessageStatus(messageId, 'failed');
      return;
    }

    final online = _getOnlineDevice(targetDeviceId);
    if (online == null) {
      _log.w('sendTextMessage: target $targetDeviceId offline, messageId=$messageId pending');
      return;
    }

    try {
      await _tcpService.connect(online);
      if (!_tcpService.isConnected(online.deviceId)) {
        throw StateError('failed to connect to ${online.deviceId}');
      }
      _tcpService.send(
        targetDeviceId,
        buildTextFrame(
          messageId: messageId,
          senderDeviceId: _myDeviceInfo.deviceId,
          timestamp: timestamp,
          text: text,
          replyToMessageId: replyToMessageId,
        ),
      );
      await _db.updateMessageStatus(messageId, 'sent');
      _log.i('sendTextMessage: sent to $targetDeviceId, messageId=$messageId');
    } catch (e) {
      _log.e('sendTextMessage: failed to send $messageId', e);
      await _db.incrementMessageRetryCount(messageId);
      await _db.updateMessageStatus(messageId, 'failed');
    }
  }

  /// 发送图片消息
  Future<void> sendImageMessage(
    String targetDeviceId,
    String filePath, {
    String? replyToMessageId,
  }) async {
    await _sendMediaMessage(
      targetDeviceId: targetDeviceId,
      type: MessageType.image,
      filePath: filePath,
      replyToMessageId: replyToMessageId,
    );
  }

  /// 发送语音消息
  Future<void> sendAudioMessage(
    String targetDeviceId,
    String filePath, {
    int durationSec = 0,
    String? replyToMessageId,
  }) async {
    await _sendMediaMessage(
      targetDeviceId: targetDeviceId,
      type: MessageType.audio,
      filePath: filePath,
      durationSec: durationSec,
      replyToMessageId: replyToMessageId,
    );
  }

  /// 发送文件消息；文件名是图片扩展名时改按图片消息发送，
  /// 对端按图片气泡展示（覆盖文件选择器/文件夹/拖拽等所有发文件入口）
  Future<void> sendFileMessage(
    String targetDeviceId,
    String filePath,
    String fileName,
    int fileSize, {
    String? replyToMessageId,
  }) async {
    if (_isImageFileName(fileName)) {
      _log.i('sendFileMessage: $fileName 是图片，按图片消息发送');
      await sendImageMessage(
        targetDeviceId,
        filePath,
        replyToMessageId: replyToMessageId,
      );
      return;
    }
    await _sendMediaMessage(
      targetDeviceId: targetDeviceId,
      type: MessageType.file,
      filePath: filePath,
      fileName: fileName,
      fileSize: fileSize,
      replyToMessageId: replyToMessageId,
    );
  }

  /// 发送文件夹消息：先发一条 folder 清单，再把目录里的文件逐个走
  /// fileMeta/fileChunk 流式发送（不压缩、不打包）。
  Future<void> sendFolderMessage(
    String targetDeviceId,
    String dirPath,
    String folderName, {
    String? replyToMessageId,
  }) async {
    final entries = await FolderArchiveService().listFiles(dirPath);
    final totalSize = entries.fold<int>(0, (sum, e) => sum + e.size);
    final messageId = const Uuid().v4();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final content = jsonEncode({'c': entries.length, 't': totalSize});
    _log.i('sendFolderMessage: target=$targetDeviceId, folder=$folderName, '
        'files=${entries.length}, size=$totalSize');

    await _db.insertMessage(MessagesCompanion(
      id: Value(messageId),
      conversationId: Value(targetDeviceId),
      senderDeviceId: Value(_myDeviceInfo.deviceId),
      isMe: const Value(true),
      type: const Value('folder'),
      content: Value(content),
      fileName: Value(folderName),
      fileSize: Value(totalSize),
      filePath: Value(dirPath),
      replyToMessageId: Value(replyToMessageId),
      status: const Value('pending'),
      timestamp: Value(timestamp),
    ));
    await _updateConversationPreview(
      targetDeviceId,
      _mediaPreviewMarker(MessageType.folder, 'folder', folderName),
      timestamp,
    );

    if (isDeviceBlocked(targetDeviceId)) {
      await _db.updateMessageStatus(messageId, 'failed');
      return;
    }
    final online = _getOnlineDevice(targetDeviceId);
    if (online == null) return;

    try {
      await _tcpService.connect(online);
      if (!_tcpService.isConnected(online.deviceId)) {
        throw StateError('failed to connect to ${online.deviceId}');
      }
      await _sendFolderEntries(
        targetDeviceId: targetDeviceId,
        messageId: messageId,
        dirPath: dirPath,
        folderName: folderName,
        entries: entries,
        totalSize: totalSize,
        replyToMessageId: replyToMessageId,
      );
      await _db.updateMessageStatus(messageId, 'sent');
    } catch (e) {
      _log.e('sendFolderMessage: failed $messageId', e);
      await _db.incrementMessageRetryCount(messageId);
      await _db.updateMessageStatus(messageId, 'failed');
      _notifyTransferProgress(FileTransferProgress(
        messageId: messageId,
        conversationId: targetDeviceId,
        isUpload: true,
        totalBytes: totalSize,
        transferredBytes: 0,
        failed: true,
      ));
    }
  }

  /// 发清单 + 逐文件分片（不压缩）
  Future<void> _sendFolderEntries({
    required String targetDeviceId,
    required String messageId,
    required String dirPath,
    required String folderName,
    required List<FolderEntry> entries,
    required int totalSize,
    String? replyToMessageId,
    int? timestamp,
  }) async {
    final sentAt = timestamp ?? DateTime.now().millisecondsSinceEpoch;
    final manifest = buildFolderManifestFrame(
      messageId: messageId,
      senderDeviceId: _myDeviceInfo.deviceId,
      timestamp: sentAt,
      folderName: folderName,
      fileSize: totalSize,
      folderFileCount: entries.length,
      files: [
        for (final entry in entries) {'p': entry.path, 's': entry.size},
      ],
      replyToMessageId: replyToMessageId,
    );
    _log.i('_sendFolderEntries: manifest keys=${manifest.metadata.keys.toList()}, '
        'files=${entries.length}');
    _tcpService.send(targetDeviceId, manifest);
    // 等接收方为清单建好接收状态：拒收会回 accepted=false，提前终止
    final folderAccepted = await _waitFileAck(messageId);
    if (!folderAccepted) throw const _FileRejectedException();

    var sentBytes = 0;
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      final transferId = '$messageId#$index';
      final file = File(p.join(dirPath, entry.path));
      if (!await file.exists()) {
        throw StateError('folder file missing: ${entry.path}');
      }
      final totalChunks = (entry.size + _chunkSize - 1) ~/ _chunkSize;
      _tcpService.send(
        targetDeviceId,
        buildFileMetaFrame(
          messageId: messageId,
          senderDeviceId: _myDeviceInfo.deviceId,
          timestamp: sentAt,
          fileName: entry.path,
          fileSize: entry.size,
          chunkSize: _chunkSize,
          totalChunks: totalChunks,
          mediaType: MessageType.folder,
          folderFileCount: entries.length,
          transferId: transferId,
          folderMessageId: messageId,
          folderName: folderName,
          folderPath: entry.path,
          folderIndex: index,
          replyToMessageId: replyToMessageId,
        ),
      );
      // 等接收方为该文件建好传输（收到 ack）再发分片，否则分片会先到而被丢弃
      final accepted = await _waitFileAck(transferId);
      if (!accepted) throw const _FileRejectedException();

      final raf = await file.open();
      var unflushedBytes = 0;
      try {
        for (var i = 0; i < totalChunks; i++) {
          final chunk = await raf.read(_chunkSize);
          if (chunk.isEmpty) {
            throw StateError('folder file truncated: ${entry.path}');
          }
          _tcpService.send(
            targetDeviceId,
            buildFileChunkFrame(
              messageId: messageId,
              transferId: transferId,
              chunkIndex: i,
              chunkBytes: chunk,
            ),
          );
          unflushedBytes += chunk.length;
          sentBytes += chunk.length;
          // 流控：每 1MB 推一次内核，避免整个目录堆在 Dart 发送缓冲里
          if (unflushedBytes >= _flushThreshold || i == totalChunks - 1) {
            await _tcpService.flush(targetDeviceId);
            unflushedBytes = 0;
          }
          _notifyTransferProgress(FileTransferProgress(
            messageId: messageId,
            conversationId: targetDeviceId,
            isUpload: true,
            totalBytes: totalSize,
            transferredBytes: sentBytes.clamp(0, totalSize),
          ));
        }
      } finally {
        await raf.close();
      }
    }
    _notifyTransferProgress(FileTransferProgress(
      messageId: messageId,
      conversationId: targetDeviceId,
      isUpload: true,
      totalBytes: totalSize,
      transferredBytes: totalSize,
      completed: true,
    ));
  }

  /// 按扩展名判断图片文件（与图片气泡渲染支持的格式对齐）
  static const _imageFileExtensions = {
    '.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic', '.heif', '.avif',
  };

  static bool _isImageFileName(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return false;
    return _imageFileExtensions.contains(fileName.substring(dot).toLowerCase());
  }

  Future<void> _sendMediaMessage({
    required String targetDeviceId,
    required MessageType type,
    required String filePath,
    String? fileName,
    int? fileSize,
    int durationSec = 0,
    int? folderFileCount,
    String? replyToMessageId,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      _log.e('_sendMediaMessage: file not found $filePath');
      return;
    }

    final actualFileName = fileName ?? file.path.split('/').last;
    final actualFileSize = fileSize ?? await file.length();
    // 大文件走分片（RandomAccessFile 逐片读），只有小文件整帧才需要全量字节，
    // 避免大文件发送前先整读到内存
    final bytes =
        actualFileSize <= _chunkThreshold ? await file.readAsBytes() : null;

    final messageId = const Uuid().v4();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    _log.i('_sendMediaMessage: type=${type.name}, target=$targetDeviceId, '
        'messageId=$messageId, file=$actualFileName, size=$actualFileSize, replyTo=$replyToMessageId');

    final localPath = await _fileStorageService.copyFileToConversation(
      targetDeviceId,
      filePath,
    );

    final typeString = switch (type) {
      MessageType.image => 'image',
      MessageType.audio => 'audio',
      MessageType.file => 'file',
      MessageType.folder => 'folder',
      _ => 'file',
    };

    // 文件夹消息把文件数编码进 content（DB 不加列），气泡据此显示"N 个文件"；
    // 其余媒体 content 仍存文件名。
    String contentFor(String name) => type == MessageType.folder
        ? jsonEncode({'c': folderFileCount ?? 0})
        : name;

    await _db.insertMessage(MessagesCompanion(
      id: Value(messageId),
      conversationId: Value(targetDeviceId),
      senderDeviceId: Value(_myDeviceInfo.deviceId),
      isMe: const Value(true),
      type: Value(typeString),
      content: Value(contentFor(actualFileName)),
      fileName: Value(actualFileName),
      fileSize: Value(actualFileSize),
      audioDurationSeconds: Value(type == MessageType.audio ? durationSec : null),
      filePath: Value(localPath),
      replyToMessageId: Value(replyToMessageId),
      status: const Value('pending'),
      timestamp: Value(timestamp),
    ));

    await _updateConversationPreview(
      targetDeviceId,
      _mediaPreviewMarker(type, typeString, actualFileName),
      timestamp,
    );

    if (isDeviceBlocked(targetDeviceId)) {
      _log.w('_sendMediaMessage: target $targetDeviceId is blocked, messageId=$messageId failed');
      await _db.updateMessageStatus(messageId, 'failed');
      return;
    }

    final online = _getOnlineDevice(targetDeviceId);
    if (online == null) {
      _log.w('_sendMediaMessage: target $targetDeviceId offline, messageId=$messageId pending');
      return;
    }

    try {
      await _tcpService.connect(online);
      if (!_tcpService.isConnected(online.deviceId)) {
        throw StateError('failed to connect to ${online.deviceId}');
      }

      if (actualFileSize > _chunkThreshold) {
        await _sendFileInChunks(
          targetDeviceId: targetDeviceId,
          messageId: messageId,
          filePath: filePath,
          fileName: actualFileName,
          fileSize: actualFileSize,
          mediaType: type,
          replyToMessageId: replyToMessageId,
          audioDurationSeconds:
              type == MessageType.audio ? durationSec : null,
          folderFileCount: folderFileCount,
        );
      } else {
        _tcpService.send(
          targetDeviceId,
          buildMediaFrame(
            type: type,
            messageId: messageId,
            senderDeviceId: _myDeviceInfo.deviceId,
            timestamp: timestamp,
            fileName: actualFileName,
            fileSize: actualFileSize,
            replyToMessageId: replyToMessageId,
            audioDurationSeconds:
                type == MessageType.audio ? durationSec : null,
            folderFileCount: folderFileCount,
            fileBytes: bytes!,
          ),
        );
      }

      await _db.updateMessageStatus(messageId, 'sent');
      _log.i('_sendMediaMessage: sent to $targetDeviceId, messageId=$messageId');
    } on _FileRejectedException {
      // 对方拒收：区别于网络失败，状态置 rejected（不可重试）
      _log.i('_sendMediaMessage: $messageId rejected by peer');
      await _db.updateMessageStatus(messageId, 'rejected');
      _notifyTransferProgress(FileTransferProgress(
        messageId: messageId,
        conversationId: targetDeviceId,
        isUpload: true,
        totalBytes: actualFileSize,
        transferredBytes: 0,
        failed: true,
      ));
    } catch (e) {
      _log.e('_sendMediaMessage: failed to send $messageId', e);
      await _db.incrementMessageRetryCount(messageId);
      await _db.updateMessageStatus(messageId, 'failed');
      _notifyTransferProgress(FileTransferProgress(
        messageId: messageId,
        conversationId: targetDeviceId,
        isUpload: true,
        totalBytes: actualFileSize,
        transferredBytes: 0,
        failed: true,
      ));
    }
  }

  /// 分片发送文件
  Future<void> _sendFileInChunks({
    required String targetDeviceId,
    required String messageId,
    required String filePath,
    required String fileName,
    required int fileSize,
    MessageType mediaType = MessageType.file,
    String? replyToMessageId,
    int? audioDurationSeconds,
    int? folderFileCount,
  }) async {
    final totalChunks = (fileSize + _chunkSize - 1) ~/ _chunkSize;
    _log.i('_sendFileInChunks: messageId=$messageId, file=$fileName, size=$fileSize, '
        'chunks=$totalChunks, mediaType=${mediaType.name}, replyTo=$replyToMessageId');

    _tcpService.send(
      targetDeviceId,
      buildFileMetaFrame(
        messageId: messageId,
        senderDeviceId: _myDeviceInfo.deviceId,
        timestamp: DateTime.now().millisecondsSinceEpoch,
        fileName: fileName,
        fileSize: fileSize,
        chunkSize: _chunkSize,
        totalChunks: totalChunks,
        mediaType: mediaType,
        replyToMessageId: replyToMessageId,
        audioDurationSeconds: audioDurationSeconds,
        folderFileCount: folderFileCount,
      ),
    );

    // 等接收方 ack 再发分片：接收方关闭"自动接收"时，用户接受才回
    // accepted=true；拒收抛 [_FileRejectedException]，超时走一般发送失败
    final accepted = await _waitFileAck(messageId);
    if (!accepted) throw const _FileRejectedException();

    final file = File(filePath);
    final raf = await file.open();
    var unflushedBytes = 0;
    try {
      for (var i = 0; i < totalChunks; i++) {
        final chunk = await raf.read(_chunkSize);
        if (chunk.isEmpty) {
          // 文件在发送过程中被截断：继续发空片只会产出坏文件
          throw StateError('file truncated while sending: $filePath');
        }
        _tcpService.send(
          targetDeviceId,
          buildFileChunkFrame(
            messageId: messageId,
            chunkIndex: i,
            chunkBytes: chunk,
          ),
        );
        unflushedBytes += chunk.length;
        // 流控：攒够 1MB（或最后一片）就把 Dart 侧发送缓冲推给内核，
        // 避免整个文件先堆在内存里；连接已断时这里会抛错、按发送失败处理
        if (unflushedBytes >= _flushThreshold || i == totalChunks - 1) {
          await _tcpService.flush(targetDeviceId);
          unflushedBytes = 0;
        }
        final transferred = ((i + 1) * _chunkSize).clamp(0, fileSize);
        _notifyTransferProgress(FileTransferProgress(
          messageId: messageId,
          conversationId: targetDeviceId,
          isUpload: true,
          totalBytes: fileSize,
          transferredBytes: transferred,
        ));
        _log.d('_sendFileInChunks: sent chunk $i/$totalChunks for $messageId');
      }
    } finally {
      await raf.close();
    }

    _notifyTransferProgress(FileTransferProgress(
      messageId: messageId,
      conversationId: targetDeviceId,
      isUpload: true,
      totalBytes: fileSize,
      transferredBytes: fileSize,
      completed: true,
    ));
    _log.i('_sendFileInChunks: completed $messageId');
  }

  /// 接收前确认的超时时长（用户不操作按拒绝处理）
  static const Duration _fileRequestTimeout = Duration(seconds: 60);

  /// 发起文件接收确认：推送请求给 UI 弹窗，等待接收/拒绝（超时按拒绝）
  Future<bool> _requestFileAcceptance(FileReceiveRequest request) async {
    final completer = Completer<bool>();
    _pendingFileRequests[request.messageId] = completer;
    _fileRequestController?.add(request);
    try {
      return await completer.future
          .timeout(_fileRequestTimeout, onTimeout: () => false);
    } finally {
      _pendingFileRequests.remove(request.messageId);
    }
  }

  /// UI 侧提交确认结果：[accept] true=接收，false=拒绝
  void respondFileRequest(String messageId, bool accept) {
    _pendingFileRequests[messageId]?.complete(accept);
  }

  /// 发送端等待接收方的 fileAck（true=接受，false=拒收；超时抛异常）
  Future<bool> _waitFileAck(String messageId) {
    final completer = Completer<bool>();
    _fileAckCompleters[messageId] = completer;
    return completer.future
        .whenComplete(() => _fileAckCompleters.remove(messageId))
        .timeout(_fileRequestTimeout);
  }

  /// 对端显示名：在线昵称 > 本地备注/已知设备名 > 空串（UI 兜底"用户"）
  Future<String> _resolvePeerName(String deviceId) async {
    final online = _getOnlineDevice(deviceId);
    if (online != null && online.displayName.isNotEmpty) {
      return online.displayName;
    }
    final known = await _db.getKnownDevice(deviceId);
    return known?.effectiveName ?? '';
  }

  /// 修改本机展示名
  Future<void> setDisplayName(String name) async {
    final trimmed = name.trim();
    _log.i('setDisplayName: $trimmed');
    _myDeviceInfo.displayName = trimmed;
    await _deviceInfoService.setDisplayName(trimmed);
    // 立即广播一次，让局域网内设备尽快看到新昵称
    await _discoveryService.broadcastNow();
  }

  /// 是否已显式设置过昵称（启动时引导设置用）
  Future<bool> hasCustomDisplayName() =>
      _deviceInfoService.hasCustomDisplayName();

  /// 设置会话免打扰
  Future<void> setConversationMuted(String conversationId, bool muted) async {
    _log.i('setConversationMuted: conversationId=$conversationId, muted=$muted');
    await _settingsService.setConversationMuted(conversationId, muted);
    final mutedConversations = await _settingsService.getMutedConversations();
    _mutedConversationsController?.add(mutedConversations);
  }

  /// 设置会话/设备置顶
  ///
  /// 如果该设备尚无会话记录，会使用 [displayName] 创建一条空的置顶会话。
  Future<void> pinConversation(
    String conversationId,
    bool isPinned, {
    String? displayName,
  }) async {
    _log.i('pinConversation: conversationId=$conversationId, isPinned=$isPinned');
    final existing = await (_db.select(_db.conversations)
          ..where((c) => c.id.equals(conversationId)))
        .getSingleOrNull();
    if (existing == null) {
      await _db.upsertConversation(ConversationsCompanion(
        id: Value(conversationId),
        displayName: Value(displayName ?? trService('user')),
        isPinned: Value(isPinned),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ));
    } else {
      await _db.pinConversation(conversationId, isPinned);
    }
  }

  /// 屏蔽/取消屏蔽设备
  Future<void> setDeviceBlocked(String deviceId, bool blocked) async {
    _log.i('setDeviceBlocked: deviceId=$deviceId, blocked=$blocked');
    await _settingsService.setDeviceBlocked(deviceId, blocked);
    if (blocked) {
      _blockedDeviceIds.add(deviceId);
      _tcpService.disconnect(deviceId);
    } else {
      _blockedDeviceIds.remove(deviceId);
    }
    _tcpService.blockedDeviceIds
      ..clear()
      ..addAll(_blockedDeviceIds);
    _blockedDevicesController?.add({..._blockedDeviceIds});
  }

  /// 是否已屏蔽某设备（内存同步查询）
  bool isDeviceBlocked(String deviceId) => _blockedDeviceIds.contains(deviceId);

  /// 获取被屏蔽设备集合
  Set<String> get blockedDeviceIds => {..._blockedDeviceIds};

  /// 设置设备备注名（null/空白 = 清除备注，恢复显示对方昵称）。
  /// 备注是纯本地数据不同步；会话显示名同步刷新为有效名（备注优先）。
  Future<void> setDeviceRemark(String deviceId, String? remark) async {
    final trimmed = remark?.trim();
    final value = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    _log.i('setDeviceRemark: deviceId=$deviceId, remark=$value');
    await _db.updateKnownDeviceRemark(deviceId, value);
    final known = await _db.getKnownDevice(deviceId);
    final online = _getOnlineDevice(deviceId);
    final effective = value ??
        (online != null && online.displayName.isNotEmpty
            ? online.displayName
            : null) ??
        known?.displayName ??
        trService('user');
    await _db.updateConversationDisplayName(deviceId, effective);
  }

  // ---------------------------------------------------------------------------
  // 身份信任
  // ---------------------------------------------------------------------------

  /// 认证握手时的信任检查（TcpService 回调）
  Future<TrustDecision> _onTrustCheck(
    String deviceId,
    List<int> publicKeyBytes,
  ) async {
    if (isDeviceBlocked(deviceId)) return TrustDecision.blocked;

    final known = await _db.getKnownDevice(deviceId);
    if (known == null) return TrustDecision.ok; // 新设备：TOFU
    if (known.trustState == 'blocked') return TrustDecision.blocked;

    final pinned = known.publicKey;
    final presented = base64Encode(publicKeyBytes);
    if (pinned != null && pinned != presented) {
      // 公钥与信任 pin 不一致：可能是冒充/中间人。同一 deviceId+公钥只告警一次，
      // 避免广播驱动的每次重连尝试都弹窗。
      final alertKey = '$deviceId|$presented';
      if (_alertedMismatches.add(alertKey)) {
        _log.w('_onTrustCheck: identity mismatch for $deviceId (${known.displayName})');
        _identityAlertController?.add(IdentityAlert(
          deviceId: deviceId,
          publicKey: presented,
          displayName: known.displayName,
        ));
      }
      return TrustDecision.mismatch;
    }
    return TrustDecision.ok;
  }

  /// 认证通过（TcpService 回调）：TOFU 写入信任 pin（幂等）
  void _onAuthenticated(String deviceId, List<int> publicKeyBytes) async {
    final presented = base64Encode(publicKeyBytes);
    final known = await _db.getKnownDevice(deviceId);
    if (known?.publicKey == presented) return;
    if (known?.publicKey == null) {
      await _db.updateKnownDeviceTrust(
        deviceId,
        publicKey: presented,
        trustState: 'trusted',
        firstTrustedAt: DateTime.now().millisecondsSinceEpoch,
      );
      _log.i('_onAuthenticated: pinned identity for $deviceId');
    }
  }

  /// 接受对方的新身份（用户已人工核对）：更新信任 pin 并重新连接
  Future<void> acceptNewIdentity(String deviceId, String publicKey) async {
    _alertedMismatches.removeWhere((k) => k.startsWith('$deviceId|'));
    await _db.updateKnownDeviceTrust(
      deviceId,
      publicKey: publicKey,
      trustState: 'trusted',
      firstTrustedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _log.i('acceptNewIdentity: updated pin for $deviceId');
    final online = _getOnlineDevice(deviceId);
    if (online != null) await _tcpService.connect(online);
  }

  /// 暂不信任对方的新身份：阻断该设备（沿用现有屏蔽机制，可随时解除）
  Future<void> rejectNewIdentity(String deviceId) async {
    _alertedMismatches.removeWhere((k) => k.startsWith('$deviceId|'));
    _log.w('rejectNewIdentity: blocking $deviceId');
    await setDeviceBlocked(deviceId, true);
  }

  /// 设置当前正在查看的会话 ID，null 表示不在任何聊天页
  void setCurrentConversationId(String? conversationId) {
    _currentConversationId = conversationId;
    _log.d('setCurrentConversationId: $conversationId');
    if (conversationId != null && AppVisibilityService.instance.isForeground) {
      unawaited(markConversationRead(conversationId));
    }
  }

  /// 某会话是否正在前台查看（GroupService 抑制群消息未读/通知用）。
  ///
  /// 必须同时满足"选中了该会话"和"窗口真的在用户眼前"：关闭到托盘、
  /// 最小化、切到其他应用时聊天页 widget 还在树上，但消息应记未读并通知。
  Future<bool> isConversationActive(String conversationId) async {
    if (_currentConversationId != conversationId) return false;
    await AppVisibilityService.instance.refreshDesktop();
    return AppVisibilityService.instance.isForeground;
  }

  /// 把某个会话标记为已读：清未读、清 @ 前缀、撤掉系统通知。
  /// 打开会话、窗口从后台恢复、点击通知时都会走到这里。
  Future<void> markConversationRead(String conversationId) async {
    await _db.clearUnreadCount(conversationId);
    await _db.clearMentionedMePrefix(conversationId);
    await NotificationService().cancelForConversation(conversationId);
    await TaskbarService.instance.clearAttention();
  }

  /// 窗口重新回到前台：当前打开的会话用户已经能看到，补记已读
  Future<void> _onAppForeground() async {
    final conversationId = _currentConversationId;
    if (conversationId != null) {
      await markConversationRead(conversationId);
    } else {
      await TaskbarService.instance.clearAttention();
    }
  }

  /// 群消息系统通知：标题为群名，正文为"发送者昵称: 内容"。
  /// 免打扰检查沿用 [_showMessageNotification] 的 muted 逻辑；
  /// [mentionsMe] 为 true（被@，含@所有人）时突破免打扰，正文带 [有人@我] 前缀。
  /// 群会话 id 是 `group:<groupId>`，不能走 1:1 的在线设备昵称解析，
  /// 所以标题/正文由调用方（GroupService）显式传入。
  Future<void> showGroupMessageNotification({
    required String groupName,
    required String senderName,
    required String content,
    required String conversationId,
    bool mentionsMe = false,
  }) async {
    final isMuted = await _settingsService.isConversationMuted(conversationId);
    if (isMuted && !mentionsMe) {
      _log.d('showGroupMessageNotification: conversation $conversationId is muted');
      return;
    }
    // 摘要标记先解析成当前语言文本（通知是瞬态文案，不落库）
    final resolved = trServicePreview(content);
    final body = senderName.isEmpty ? resolved : '$senderName: $resolved';
    final badgeCount = await _db.getTotalUnreadCount();
    await NotificationService().showMessageNotification(
      id: NotificationService.notificationIdFor(conversationId),
      title: groupName,
      body: mentionsMe ? '${trService('mentionedMe')} $body' : body,
      payload: conversationId,
      badgeCount: badgeCount,
    );
  }

  /// 获取当前 UDP 端口
  Future<int> getUdpPort() => _settingsService.getUdpPort();

  /// 获取当前 TCP 端口
  Future<int> getTcpPort() => _settingsService.getTcpPort();

  /// 设置 UDP 端口
  Future<void> setUdpPort(int port) async {
    _log.i('setUdpPort: $port');
    await _settingsService.setUdpPort(port);
  }

  /// 设置 TCP 端口
  Future<void> setTcpPort(int port) async {
    _log.i('setTcpPort: $port');
    await _settingsService.setTcpPort(port);
  }





  /// 撤回消息
  Future<void> recallMessage(String messageId) async {
    _log.i('recallMessage: $messageId');
    final message = await (_db.select(_db.messages)..where((m) => m.id.equals(messageId))).getSingleOrNull();
    if (message == null) {
      _log.w('recallMessage: message $messageId not found');
      return;
    }
    if (!message.isMe) {
      _log.w('recallMessage: cannot recall received message $messageId');
      return;
    }

    // 只允许撤回发送后 120 秒内的消息（服务侧兜底，防菜单停留超时）
    final age = DateTime.now().millisecondsSinceEpoch - message.timestamp;
    if (age > 120 * 1000) {
      _log.w('recallMessage: message $messageId is older than 120s, cannot recall');
      return;
    }

    await _db.updateMessageStatus(messageId, 'recalled');

    final online = _getOnlineDevice(message.conversationId);
    if (online != null) {
      await _tcpService.connect(online);
      _tcpService.send(
        message.conversationId,
        buildRecallFrame(
          messageId: messageId,
          senderDeviceId: _myDeviceInfo.deviceId,
          timestamp: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      _log.i('recallMessage: sent recall notification for $messageId');
    }
  }
  /// 转发消息到指定会话
  Future<void> forwardMessage(Message message, String targetDeviceId) async {
    _log.i('forwardMessage: ${message.id} to $targetDeviceId');

    if (message.type == 'text') {
      final text = message.content;
      if (text == null || text.isEmpty) {
        _log.w('forwardMessage: text message ${message.id} has no content');
        return;
      }
      await sendTextMessage(targetDeviceId, text);
      return;
    }

    final path = message.filePath;
    if (path == null) {
      _log.w('forwardMessage: media message ${message.id} has no filePath');
      return;
    }

    // 文件夹消息：1:1 目录直接重新流式发送；群里的 tar 包先解开再发
    if (message.type == 'folder') {
      final dir = await _resolveFolderDir(path, message.fileName);
      if (dir == null) {
        _log.w('forwardMessage: folder not found $path');
        return;
      }
      await sendFolderMessage(
        targetDeviceId,
        dir,
        message.fileName ?? p.basename(dir),
      );
      return;
    }

    final file = File(path);
    if (!await file.exists()) {
      _log.w('forwardMessage: file not found $path');
      return;
    }

    final fileName = message.fileName ?? path.split('/').last;
    final fileSize = message.fileSize ?? await file.length();

    switch (message.type) {
      case 'image':
        await sendImageMessage(targetDeviceId, path);
        break;
      case 'audio':
        await sendAudioMessage(targetDeviceId, path, durationSec: message.audioDurationSeconds ?? 0);
        break;
      case 'file':
        await sendFileMessage(targetDeviceId, path, fileName, fileSize);
        break;
      default:
        await sendFileMessage(targetDeviceId, path, fileName, fileSize);
    }
  }
  /// 重试发送失败的消息
  Future<void> retryMessage(Message message) async {
    if (!message.isMe) {
      _log.w('retryMessage: cannot retry received message ${message.id}');
      return;
    }
    if (message.status != 'pending' && message.status != 'failed') {
      _log.w('retryMessage: message ${message.id} status=${message.status}, skip');
      return;
    }

    _log.i('retryMessage: ${message.id}, type=${message.type}');
    await _db.updateMessageStatus(message.id, 'pending');
    await _db.updateMessageRetryCount(message.id, 0);

    final online = _getOnlineDevice(message.conversationId);
    if (online == null) {
      _log.w('retryMessage: target ${message.conversationId} offline');
      return;
    }

    try {
      await _resendMessageToDevice(message, online);
      await _db.updateMessageStatus(message.id, 'sent');
      await _db.updateMessageRetryCount(message.id, 0);
      _log.i('retryMessage: ${message.id} sent');
    } catch (e) {
      _log.e('retryMessage: ${message.id} failed', e);
      await _db.updateMessageRetryCount(message.id, 1);
      await _db.updateMessageStatus(message.id, 'failed');
    }
  }

  /// 把消息通过网络重新发送给目标设备（不修改数据库状态）
  Future<void> _resendMessageToDevice(Message message, OnlineDevice target) async {
    await _tcpService.connect(target);
    if (!_tcpService.isConnected(target.deviceId)) {
      throw StateError('failed to connect to ${target.deviceId}');
    }

    if (message.type == 'text') {
      final text = message.content;
      if (text == null || text.isEmpty) {
        throw ArgumentError('text message ${message.id} has no content');
      }
      _tcpService.send(
        target.deviceId,
        buildTextFrame(
          messageId: message.id,
          senderDeviceId: _myDeviceInfo.deviceId,
          timestamp: message.timestamp,
          text: text,
          replyToMessageId: message.replyToMessageId,
        ),
      );
      return;
    }

    if (message.type == 'call') {
      final info = parseCallLogContent(message.content);
      if (info == null) {
        throw ArgumentError('call message ${message.id} has invalid content');
      }
      _tcpService.send(
        target.deviceId,
        buildCallLogFrame(
          messageId: message.id,
          senderDeviceId: _myDeviceInfo.deviceId,
          timestamp: message.timestamp,
          audioOnly: info.audioOnly,
          durationSec: info.durationSec,
          result: info.result,
        ),
      );
      return;
    }

    final path = message.filePath;
    if (path == null) {
      throw ArgumentError('media message ${message.id} has no filePath');
    }

    // 文件夹消息：目录还在就按原消息 id 重发清单 + 逐个文件，不重新打包
    if (message.type == 'folder') {
      final dir = await _resolveFolderDir(path, message.fileName);
      if (dir == null) {
        throw StateError('folder not found: $path');
      }
      final entries = await FolderArchiveService().listFiles(dir);
      final totalSize = entries.fold<int>(0, (sum, e) => sum + e.size);
      await _sendFolderEntries(
        targetDeviceId: target.deviceId,
        messageId: message.id,
        dirPath: dir,
        folderName: message.fileName ?? p.basename(dir),
        entries: entries,
        totalSize: totalSize,
        replyToMessageId: message.replyToMessageId,
        timestamp: message.timestamp,
      );
      return;
    }

    final fileName = message.fileName ?? path.split('/').last;
    final fileSize = message.fileSize ?? await File(path).length();
    final folderCount = message.type == 'folder'
        ? _folderCountFromContent(message.content)
        : null;

    if (fileSize > _chunkThreshold) {
      await _sendFileInChunks(
        targetDeviceId: target.deviceId,
        messageId: message.id,
        filePath: path,
        fileName: fileName,
        fileSize: fileSize,
        mediaType: message.type == 'folder'
            ? MessageType.folder
            : MessageType.file,
        folderFileCount: folderCount,
        replyToMessageId: message.replyToMessageId,
      );
    } else {
      final bytes = await _fileStorageService.readFile(path);
      final type = switch (message.type) {
        'image' => MessageType.image,
        'audio' => MessageType.audio,
        'file' => MessageType.file,
        'folder' => MessageType.folder,
        _ => MessageType.file,
      };
      _tcpService.send(
        target.deviceId,
        buildMediaFrame(
          type: type,
          messageId: message.id,
          senderDeviceId: _myDeviceInfo.deviceId,
          timestamp: message.timestamp,
          fileName: fileName,
          fileSize: fileSize,
          replyToMessageId: message.replyToMessageId,
          folderFileCount: folderCount,
          fileBytes: bytes,
        ),
      );
    }
  }

  /// 定时自动重试 pending/failed 的消息
  /// 送达回执超时：超过该时长未收到回执即判定对方实际已下线
  ///（LAN 上回执正常是毫秒级；文件消息 status 在分片发完后才置 sent，
  /// 回执紧随其后，不受大文件传输时长影响）
  static const Duration _deliveryReceiptTimeout = Duration(seconds: 30);

  Future<void> _retryFailedMessages() async {
    await _downgradeStaleUndelivered();
    await _sweepStaleIncomingTransfers();
    final messages = await _db.getMessagesNeedingRetry(_maxRetryCount);
    if (messages.isEmpty) return;

    // 目标不在线的消息跳过且不计数，下一轮还会被查出——先按在线情况过滤，
    // 避免每轮都打印相同的 "N messages need retry" 摘要日志
    final sendable = messages
        .map((msg) => (msg, _getOnlineDevice(msg.conversationId)))
        .where((e) => e.$2 != null)
        .toList();
    if (sendable.isEmpty) {
      _log.d('_retryFailedMessages: ${messages.length} messages pending, all targets offline');
      return;
    }

    _log.i('_retryFailedMessages: ${sendable.length} messages need retry');
    for (final (msg, online) in sendable) {
      try {
        await _resendMessageToDevice(msg, online!);
        await _db.updateMessageStatus(msg.id, 'sent');
        await _db.updateMessageRetryCount(msg.id, 0);
        _log.i('_retryFailedMessages: resent ${msg.id}');
      } catch (e) {
        _log.e('_retryFailedMessages: ${msg.id} failed', e);
        final newCount = msg.retryCount + 1;
        await _db.updateMessageRetryCount(msg.id, newCount);
        await _db.updateMessageStatus(msg.id, 'failed');
      }
    }
  }

  /// incoming transfer 空闲超时：发送方中断/放弃后，残留的分片临时文件
  /// 和 map 项需要清理（旧实现泄漏内存，现在泄漏临时文件，同样要扫）
  static const Duration _incomingTransferTimeout = Duration(minutes: 5);

  Future<void> _sweepStaleIncomingTransfers() async {
    if (_incomingTransfers.isEmpty && _incomingFolders.isEmpty) return;
    final now = DateTime.now();
    final staleIds = [
      for (final e in _incomingTransfers.entries)
        if (now.difference(e.value.lastActivity) > _incomingTransferTimeout)
          e.key,
    ];
    for (final id in staleIds) {
      final transfer = _incomingTransfers.remove(id);
      if (transfer == null) continue;
      _log.w('_sweepStaleIncomingTransfers: abort $id '
          '(${transfer.receivedChunks}/${transfer.totalChunks} chunks)');
      await transfer.abort();
      _notifyTransferProgress(FileTransferProgress(
        messageId: id,
        conversationId: transfer.conversationId,
        isUpload: false,
        totalBytes: transfer.fileSize,
        transferredBytes: 0,
        failed: true,
      ));
      final folderId = transfer.folderMessageId;
      if (folderId != null) {
        final folder = _incomingFolders.remove(folderId);
        if (folder != null) {
          _log.w('_sweepStaleIncomingTransfers: folder $folderId failed '
              '(${folder.receivedFiles}/${folder.fileCount})');
          await _db.updateMessageStatus(folderId, 'failed');
          _notifyTransferProgress(FileTransferProgress(
            messageId: folderId,
            conversationId: folder.conversationId,
            isUpload: false,
            totalBytes: folder.totalSize,
            transferredBytes: folder.receivedBytes,
            failed: true,
          ));
        }
      }
    }
    // 清单到了但一个文件都没开始（发送方中途放弃）的文件夹同样收尾
    final now2 = DateTime.now();
    final activeFolderIds = {
      for (final t in _incomingTransfers.values)
        if (t.folderMessageId != null) t.folderMessageId!,
    };
    final staleFolders = [
      for (final e in _incomingFolders.entries)
        if (!activeFolderIds.contains(e.key) &&
            now2.difference(e.value.lastActivity) > _incomingTransferTimeout)
          e.key,
    ];
    for (final id in staleFolders) {
      _incomingFolders.remove(id);
      _log.w('_sweepStaleIncomingTransfers: folder $id received nothing, mark failed');
      await _db.updateMessageStatus(id, 'failed');
    }
  }

  /// 回执超时判定：消息发了但长时间没收到送达回执，
  /// 说明对方实际已下线（UDP 在线列表还没超时）。此时：
  /// 1) 未送达消息降级 pending，等对方真正回来后补发；
  /// 2) 主动断开半开的 TCP 连接，下次发送走重新建连；
  /// 3) 立即按离线处理，不等 30s 广播超时。
  Future<void> _downgradeStaleUndelivered() async {
    final stale = await _db.getConversationsWithStaleSentMessages(
      _deliveryReceiptTimeout.inMilliseconds,
    );
    for (final deviceId in stale) {
      _log.w('_downgradeStaleUndelivered: $deviceId 回执超时，判定实际已下线');
      await _db.downgradeUndeliveredToPending(deviceId);
      _tcpService.disconnect(deviceId);
      _discoveryService.markOffline(deviceId);
    }
  }

  /// 删除会话及其所有消息
  Future<void> deleteConversation(String conversationId) async {
    _log.i('deleteConversation: $conversationId');
    await _db.deleteConversation(conversationId);
  }

  /// 删除已知设备（用于设备列表中的删除）
  Future<void> deleteKnownDevice(String deviceId) async {
    _log.i('deleteKnownDevice: $deviceId');
    await _db.deleteKnownDevice(deviceId);
  }

  /// 删除单条消息
  Future<void> deleteMessage(String messageId) async {
    _log.i('deleteMessage: $messageId');
    await _db.deleteMessage(messageId);
  }

  /// 清空某个会话的所有消息
  Future<void> clearConversationMessages(String conversationId) async {
    _log.i('clearConversationMessages: $conversationId');
    await _db.clearConversationMessages(conversationId);
  }
  /// 搜索消息内容
  Future<List<Message>> searchMessages(String keyword) async {
    _log.i('searchMessages: keyword=$keyword');
    return _db.searchMessages(keyword);
  }

  /// 搜索消息内容/文件名（不匹配会话 ID），用于按会话分组展示
  Future<List<Message>> searchMessageContents(String keyword) async {
    return _db.searchMessageContents(keyword);
  }

  /// 释放资源
  Future<void> dispose() async {
    _log.i('dispose: stopping services');
    _retryTimer?.cancel();
    _retryTimer = null;
    _visibilitySubscription?.cancel();
    _visibilitySubscription = null;
    _log.i('dispose: retry timer cancelled');

    // 中止所有未完成的接收传输，清理分片临时文件
    for (final transfer in _incomingTransfers.values) {
      await transfer.abort();
    }
    _incomingTransfers.clear();
    // 未收完的文件夹消息标记失败，避免永远停在"接收中"
    for (final folder in _incomingFolders.values) {
      await _db.updateMessageStatus(folder.messageId, 'failed');
    }
    _incomingFolders.clear();
    // 挂起的文件接收确认一律按拒绝收尾
    for (final completer in _pendingFileRequests.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pendingFileRequests.clear();

    // 先广播下线通知（同步发送 UDP），再关闭 TCP，确保其他设备尽快感知。
    _discoveryService.stop();
    _log.i('dispose: discovery service stopped');

    await _tcpService.stop();
    _log.i('dispose: tcp service stopped');

    await _onlineDevicesController?.close();
    _onlineDevicesController = null;
    await _transferProgressController?.close();
    _transferProgressController = null;
    await _mutedConversationsController?.close();
    _mutedConversationsController = null;
    await _blockedDevicesController?.close();
    _blockedDevicesController = null;
    await _callSignalController?.close();
    _callSignalController = null;
    await _groupEventController?.close();
    _groupEventController = null;
    await _identityAlertController?.close();
    _identityAlertController = null;
    await _typingController?.close();
    _typingController = null;
    await _avatarPathsController?.close();
    _avatarPathsController = null;
    await _fileRequestController?.close();
    _fileRequestController = null;
    for (final timer in _avatarPullTimers.values) {
      timer.cancel();
    }
    _avatarPullTimers.clear();
  }

  void _onFrameReceived(String deviceId, ProtocolFrame frame) async {
    _log.d('_onFrameReceived: from=$deviceId, type=${frame.type.name}, payload=${frame.payload.length}');
    if (isDeviceBlocked(deviceId)) {
      _log.w('_onFrameReceived: $deviceId is blocked, dropping frame');
      return;
    }
    switch (frame.type) {
      case MessageType.text:
        _typingController?.add(TypingEvent(deviceId, false));
        await _handleTextMessage(deviceId, frame);
        break;
      case MessageType.image:
      case MessageType.audio:
      case MessageType.file:
        _typingController?.add(TypingEvent(deviceId, false));
        await _handleMediaMessage(deviceId, frame);
        break;
      case MessageType.folder:
        // 文件夹清单：只落一条 folder 消息，文件内容随后按 fileMeta/fileChunk 到达
        _typingController?.add(TypingEvent(deviceId, false));
        await _handleFolderManifest(deviceId, frame);
        break;
      case MessageType.typing:
        // 瞬态事件：不落库、不通知，转给 UI 层做 6s 超时展示
        _typingController?.add(TypingEvent(deviceId, true));
        break;
      case MessageType.avatarRequest:
        await _handleAvatarRequest(deviceId);
        break;
      case MessageType.avatarData:
        await _handleAvatarData(deviceId, frame);
        break;
      case MessageType.fileMeta:
        await _handleFileMeta(deviceId, frame);
        break;
      case MessageType.fileChunk:
        await _handleFileChunk(deviceId, frame);
        break;
      case MessageType.fileAck:
        final messageId = frame.metadata['messageId'] as String?;
        // accepted 缺省视为 true（接收方自动接受时不带该字段）
        final accepted = frame.metadata['accepted'] as bool? ?? true;
        _log.i('_onFrameReceived: fileAck messageId=$messageId accepted=$accepted');
        if (messageId != null) {
          _fileAckCompleters[messageId]?.complete(accepted);
        }
        break;
      case MessageType.deliveryReceipt:
        final messageId = frame.metadata['messageId'] as String?;
        _log.i('_onFrameReceived: deliveryReceipt messageId=$messageId');
        if (messageId != null) {
          await _db.updateMessageStatus(messageId, 'delivered');
        }
        break;
      case MessageType.recall:
        await _handleRecallMessage(deviceId, frame);
        break;
      case MessageType.callSignal:
        // 通话信令不入库，直接转给 CallService
        _callSignalController?.add({
          'fromDeviceId': deviceId,
          ...frame.metadata,
        });
        break;
      case MessageType.callLog:
        _typingController?.add(TypingEvent(deviceId, false));
        await _handleCallLogMessage(deviceId, frame);
        break;
      case MessageType.groupInvite:
      case MessageType.groupMeta:
      case MessageType.groupKicked:
      case MessageType.groupLeave:
      case MessageType.groupMsg:
      case MessageType.groupMsgFanout:
      case MessageType.groupReceipt:
      case MessageType.groupRecall:
      case MessageType.groupRecallFanout:
      case MessageType.groupSyncRequest:
      case MessageType.groupSyncResponse:
        // 群聊帧（0x70 段）：不落库不通知，统一转给 GroupService。
        // 群聊不做 typing，这里不触碰 typing 状态。
        _groupEventController?.add({
          'fromDeviceId': deviceId,
          'frameType': frame.type.name,
          ...frame.metadata,
          if (frame.payload.isNotEmpty) 'payload': frame.payload,
        });
        break;
      default:
        break;
    }
  }

  /// 修复失效的媒体文件路径：文件还在但绝对路径过期（iOS 容器 UUID 变化、
  /// 桌面端换过自定义保存根目录）时，按 会话目录/文件名 重建并回写 DB
  Future<void> _repairMediaFilePaths() async {
    final withFiles = await _db.getMessagesWithFilePath();
    var repaired = 0;
    for (final m in withFiles) {
      final stored = m.filePath!;
      // 文件夹消息的 filePath 是目录（1:1）或归档包（群聊），
      // 目录按文件 relocate 会拿到错误路径，直接跳过
      if (m.type == 'folder') continue;
      if (File(stored).existsSync()) continue;
      final relocated = await _fileStorageService.relocateIfMissing(stored);
      if (relocated != null && relocated != stored) {
        await _db.updateMessageFilePath(m.id, relocated);
        repaired++;
      }
    }
    if (repaired > 0) {
      _log.i('_repairMediaFilePaths: repaired=$repaired');
    }
  }

  Future<void> _handleFileMeta(String deviceId, ProtocolFrame frame) async {
    final metadata = frame.metadata;
    final messageId = metadata['messageId'] as String?;
    final senderDeviceId = metadata['senderDeviceId'] as String?;
    final timestamp = metadata['timestamp'] as int?;
    final fileName = metadata['fileName'] as String?;
    final fileSize = metadata['fileSize'] as int?;
    final chunkSize = metadata['chunkSize'] as int?;
    final totalChunks = metadata['totalChunks'] as int?;
    final mediaTypeValue = metadata['mediaType'] as int?;
    final replyToMessageId = metadata['replyToMessageId'] as String?;
    final audioDurationSeconds = metadata['audioDurationSeconds'] as int?;
    final folderFileCount = metadata['folderFileCount'] as int?;
    final transferId = metadata['transferId'] as String?;
    final folderMessageId = metadata['folderMessageId'] as String?;
    final folderPathValue = metadata['folderPath'] as String?;
    final folderIndex = metadata['folderIndex'] as int?;

    if (messageId == null ||
        senderDeviceId == null ||
        timestamp == null ||
        fileName == null ||
        fileSize == null ||
        chunkSize == null ||
        totalChunks == null) {
      _log.w('_handleFileMeta: invalid frame from $deviceId');
      return;
    }

    final mediaType = mediaTypeValue != null
        ? MessageType.values.firstWhere(
            (t) => t.value == mediaTypeValue,
            orElse: () => MessageType.file,
          )
        : MessageType.file;

    _log.i('_handleFileMeta: from=$deviceId, messageId=$messageId, file=$fileName, '
        'size=$fileSize, chunks=$totalChunks, mediaType=${mediaType.name}, replyTo=$replyToMessageId');

    final transferKey = transferId ?? messageId;

    // 文件夹子文件：清单阶段已整体确认过接收，这里不再逐文件弹窗；
    // 直接按相对路径写进文件夹目标目录，用 transferId 做 ack 让发送方继续
    if (folderMessageId != null) {
      final folder = _incomingFolders[folderMessageId];
      if (folder == null) {
        _log.w('_handleFileMeta: folder $folderMessageId not active, drop $fileName');
        _tcpService.send(
          deviceId,
          buildFileAckFrame(messageId: transferKey, accepted: false),
        );
        return;
      }
      final relativePath = _safeFolderRelativePath(folderPathValue ?? fileName);
      if (relativePath == null) {
        _log.w('_handleFileMeta: invalid folder path "$folderPathValue"');
        _tcpService.send(
          deviceId,
          buildFileAckFrame(messageId: transferKey, accepted: false),
        );
        return;
      }
      // 同一文件重发（重试/断点重来）：先清掉旧的一半临时文件再重新建
      final previous = _incomingTransfers.remove(transferKey);
      if (previous != null) await previous.abort();
      _incomingTransfers[transferKey] = await IncomingFileTransfer.create(
        messageId: messageId,
        senderDeviceId: senderDeviceId,
        timestamp: timestamp,
        fileName: relativePath,
        fileSize: fileSize,
        chunkSize: chunkSize,
        totalChunks: totalChunks,
        conversationId: deviceId,
        mediaType: MessageType.folder,
        replyToMessageId: replyToMessageId,
        folderFileCount: folderFileCount,
        targetFilePath: p.join(folder.targetDir, relativePath),
        folderMessageId: folderMessageId,
        folderIndex: folderIndex,
      );
      folder.lastActivity = DateTime.now();
      _tcpService.send(deviceId, buildFileAckFrame(messageId: transferKey));
      return;
    }

    // 文件名也是自报 UGC，先过滤再走接收确认/登记/保存（App Store 1.2）
    final filteredFileName =
        await ContentFilterService.instance.filterTextAsync(fileName);

    // 接收前确认（设置关闭"自动接收文件"时）：弹确认，拒绝则不登记传输、
    // 回 accepted=false 的 ack，发送端据此终止分片发送
    if (!await _settingsService.getAutoAcceptFiles()) {
      final accepted = await _requestFileAcceptance(FileReceiveRequest(
        messageId: messageId,
        conversationId: deviceId,
        senderDeviceId: senderDeviceId,
        senderName: await _resolvePeerName(senderDeviceId),
        fileName: filteredFileName,
        fileSize: fileSize,
      ));
      if (!accepted) {
        _log.i('_handleFileMeta: $messageId rejected by user');
        _tcpService.send(
          deviceId,
          buildFileAckFrame(messageId: messageId, accepted: false),
        );
        return;
      }
    }

    _incomingTransfers[transferKey] = await IncomingFileTransfer.create(
      messageId: messageId,
      senderDeviceId: senderDeviceId,
      timestamp: timestamp,
      fileName: filteredFileName,
      fileSize: fileSize,
      chunkSize: chunkSize,
      totalChunks: totalChunks,
      conversationId: deviceId,
      mediaType: mediaType,
      replyToMessageId: replyToMessageId,
      audioDurationSeconds: audioDurationSeconds,
      folderFileCount: folderFileCount,
    );

    _tcpService.send(deviceId, buildFileAckFrame(messageId: messageId));
  }

  Future<void> _handleFileChunk(String deviceId, ProtocolFrame frame) async {
    final metadata = frame.metadata;
    final messageId = metadata['messageId'] as String?;
    final chunkIndex = metadata['chunkIndex'] as int?;
    final transferId = metadata['transferId'] as String?;

    if (messageId == null || chunkIndex == null) {
      _log.w('_handleFileChunk: invalid frame from $deviceId');
      return;
    }

    // 文件夹子文件用 transferId 区分（同一 folder 消息下多个文件共享 messageId）
    final transferKey = transferId ?? messageId;
    final transfer = _incomingTransfers[transferKey];
    if (transfer == null) {
      _log.w('_handleFileChunk: no active transfer for $messageId');
      return;
    }

    try {
      await transfer.addChunk(chunkIndex, frame.payload);
    } catch (e) {
      // 分片落盘失败：立刻收尾，避免残留临时文件等到 5 分钟超时清理
      _log.e('_handleFileChunk: write chunk $chunkIndex failed for $transferKey, abort', e);
      _incomingTransfers.remove(transferKey);
      await transfer.abort();
      _notifyTransferProgress(FileTransferProgress(
        messageId: messageId,
        conversationId: deviceId,
        isUpload: false,
        totalBytes: transfer.fileSize,
        transferredBytes: 0,
        failed: true,
      ));
      return;
    }
    _log.d('_handleFileChunk: key=$transferKey, chunk=$chunkIndex, '
        'progress=${transfer.receivedChunks}/${transfer.totalChunks}');

    if (transfer.folderMessageId != null) {
      final folder = _incomingFolders[transfer.folderMessageId];
      _notifyTransferProgress(FileTransferProgress(
        messageId: transfer.folderMessageId!,
        conversationId: deviceId,
        isUpload: false,
        totalBytes: folder?.totalSize ?? transfer.fileSize,
        transferredBytes:
            (folder?.receivedBytes ?? 0) + transfer.receivedChunks * transfer.chunkSize,
      ));
    } else {
      _notifyTransferProgress(FileTransferProgress(
        messageId: messageId,
        conversationId: deviceId,
        isUpload: false,
        totalBytes: transfer.fileSize,
        transferredBytes: transfer.receivedChunks * transfer.chunkSize,
      ));
    }

    if (transfer.isComplete && transfer.folderMessageId != null) {
      await _completeFolderFile(deviceId, transferKey, transfer);
      return;
    }

    if (transfer.isComplete) {
      _log.i('_handleFileChunk: transfer complete $messageId');
      // 分片直写临时文件：收齐后 rename 落位，全程无整文件内存
      final targetPath = await _fileStorageService.allocateReceivedFilePath(
        deviceId,
        transfer.fileName,
      );
      final localPath = await transfer.finalize(targetPath);
      _notifyTransferProgress(FileTransferProgress(
        messageId: messageId,
        conversationId: deviceId,
        isUpload: false,
        totalBytes: transfer.fileSize,
        transferredBytes: transfer.fileSize,
        completed: true,
      ));

      final typeString = switch (transfer.mediaType) {
        MessageType.image => 'image',
        MessageType.audio => 'audio',
        MessageType.file => 'file',
        MessageType.folder => 'folder',
        _ => 'file',
      };
      final content = typeString == 'folder'
          ? jsonEncode({'c': transfer.folderFileCount ?? 0})
          : transfer.fileName;

      await _db.insertMessage(MessagesCompanion(
        id: Value(messageId),
        conversationId: Value(deviceId),
        senderDeviceId: Value(transfer.senderDeviceId),
        isMe: const Value(false),
        type: Value(typeString),
        content: Value(content),
        fileName: Value(transfer.fileName),
        fileSize: Value(transfer.fileSize),
        audioDurationSeconds: Value(transfer.audioDurationSeconds),
        filePath: Value(localPath),
        replyToMessageId: Value(transfer.replyToMessageId),
        status: const Value('delivered'),
        timestamp: Value(transfer.timestamp),
      ));

      await _updateConversationPreview(
        deviceId,
        _mediaPreviewMarker(transfer.mediaType, typeString, transfer.fileName),
        transfer.timestamp,
      );

      if (!await isConversationActive(deviceId)) {
        await _db.incrementUnreadCount(deviceId);
        await _showMessageNotification(
          senderDeviceId: transfer.senderDeviceId,
          conversationId: deviceId,
          content:
              _mediaPreviewMarker(transfer.mediaType, typeString, transfer.fileName),
        );
      } else {
        _log.d('_handleFileChunk: current conversation active, skip unread/notification');
      }

      _tcpService.send(deviceId, buildDeliveryReceiptFrame(messageId: messageId));
      _incomingTransfers.remove(transferKey);
    }
  }

  /// 文件夹里的一个文件收完：落盘到目标目录，累计进度；
  /// 最后一个文件到达时把整条 folder 消息标记为 delivered 并回执。
  Future<void> _completeFolderFile(
    String deviceId,
    String transferKey,
    IncomingFileTransfer transfer,
  ) async {
    // 占位删除：并发分片处理可能都看到 isComplete，只有抢到 map 项的那个收尾
    if (_incomingTransfers.remove(transferKey) == null) return;
    final targetPath = transfer.targetFilePath;
    if (targetPath == null) {
      _log.w('_completeFolderFile: missing target path for $transferKey');
      _incomingTransfers.remove(transferKey);
      await transfer.abort();
      return;
    }
    final folder = _incomingFolders[transfer.folderMessageId];
    try {
      await transfer.finalize(targetPath);
    } catch (e) {
      _log.e('_completeFolderFile: finalize failed for $transferKey', e);
      _incomingTransfers.remove(transferKey);
      await transfer.abort();
      if (folder != null) {
        _incomingFolders.remove(folder.messageId);
        await _db.updateMessageStatus(folder.messageId, 'failed');
        _notifyTransferProgress(FileTransferProgress(
          messageId: folder.messageId,
          conversationId: deviceId,
          isUpload: false,
          totalBytes: folder.totalSize,
          transferredBytes: folder.receivedBytes,
          failed: true,
        ));
      }
      return;
    }
    _incomingTransfers.remove(transferKey);
    _log.i('_completeFolderFile: ${transfer.fileName} -> $targetPath');

    if (folder == null) return;
    folder.lastActivity = DateTime.now();
    folder.receivedFiles++;
    folder.receivedBytes += transfer.fileSize;
    final done = folder.receivedFiles >= folder.fileCount;
    if (done) _incomingFolders.remove(folder.messageId);
    _notifyTransferProgress(FileTransferProgress(
      messageId: folder.messageId,
      conversationId: deviceId,
      isUpload: false,
      totalBytes: folder.totalSize,
      transferredBytes: done
          ? folder.totalSize
          : folder.receivedBytes.clamp(0, folder.totalSize),
      completed: done,
    ));
    if (done) {
      await _db.updateMessageStatus(folder.messageId, 'delivered');
      _tcpService.send(
        deviceId,
        buildDeliveryReceiptFrame(messageId: folder.messageId),
      );
      _log.i('_completeFolderFile: folder ${folder.messageId} complete '
          '(${folder.receivedFiles} files)');
    }
  }

  /// 文件夹清单：建一条 folder 消息 + 接收状态，子文件随后逐个到达。
  Future<void> _handleFolderManifest(String deviceId, ProtocolFrame frame) async {
    try {
      await _handleFolderManifestInner(deviceId, frame);
    } catch (e, st) {
      _log.e('_handleFolderManifest: unhandled error from $deviceId', e, st);
      _rejectFolderManifest(deviceId, frame);
    }
  }

  /// 清单处理失败时回 accepted=false，让发送端立刻失败而不是干等 60 秒
  void _rejectFolderManifest(String deviceId, ProtocolFrame frame) {
    final messageId = frame.metadata['messageId'] as String?;
    if (messageId == null) return;
    _tcpService.send(
      deviceId,
      buildFileAckFrame(messageId: messageId, accepted: false),
    );
  }

  Future<void> _handleFolderManifestInner(
    String deviceId,
    ProtocolFrame frame,
  ) async {
    final metadata = frame.metadata;
    final messageId = metadata['messageId'] as String?;
    final senderDeviceId = metadata['senderDeviceId'] as String?;
    final timestamp = metadata['timestamp'] as int?;
    // 旧版发送端只带 fileName（与 folderName 同值），这里做兼容回退
    final folderName =
        (metadata['folderName'] as String?) ?? (metadata['fileName'] as String?);
    final totalSize = metadata['fileSize'] as int?;
    final fileCount = metadata['folderFileCount'] as int?;
    final replyToMessageId = metadata['replyToMessageId'] as String?;
    final rawFiles = metadata['folderFiles'];

    // 旧版本对端把整个目录压成一个包单帧发送：没有文件清单，按旧格式收
    if (rawFiles is! List) {
      _log.i('_handleFolderManifest: legacy single-frame folder from $deviceId');
      await _handleMediaMessage(deviceId, frame);
      return;
    }

    if (messageId == null ||
        senderDeviceId == null ||
        timestamp == null ||
        folderName == null ||
        totalSize == null ||
        fileCount == null) {
      final dump = jsonEncode(metadata);
      _log.w('_handleFolderManifest: invalid frame from $deviceId, '
          'metadata=${dump.length > 800 ? '${dump.substring(0, 800)}...' : dump}');
      _rejectFolderManifest(deviceId, frame);
      return;
    }

    _log.i('_handleFolderManifest: from=$deviceId, messageId=$messageId, '
        'folder=$folderName, files=$fileCount, size=$totalSize');

    final filteredName =
        await ContentFilterService.instance.filterTextAsync(folderName);

    if (!await _settingsService.getAutoAcceptFiles()) {
      final accepted = await _requestFileAcceptance(FileReceiveRequest(
        messageId: messageId,
        conversationId: deviceId,
        senderDeviceId: senderDeviceId,
        senderName: await _resolvePeerName(senderDeviceId),
        fileName: filteredName,
        fileSize: totalSize,
      ));
      if (!accepted) {
        _log.i('_handleFolderManifest: $messageId rejected by user');
        await _db.insertMessage(MessagesCompanion(
          id: Value(messageId),
          conversationId: Value(deviceId),
          senderDeviceId: Value(senderDeviceId),
          isMe: const Value(false),
          type: const Value('folder'),
          content: Value(jsonEncode({'c': fileCount, 't': totalSize})),
          fileName: Value(filteredName),
          fileSize: Value(totalSize),
          replyToMessageId: Value(replyToMessageId),
          status: const Value('rejected'),
          timestamp: Value(timestamp),
        ));
        _tcpService.send(
          deviceId,
          buildFileAckFrame(messageId: messageId, accepted: false),
        );
        return;
      }
    }

    final targetDir = await _fileStorageService.folderPath(deviceId, filteredName);
    // 先建目录：接收中用户点开气泡也能看到（陆续出现的）文件列表
    await Directory(targetDir).create(recursive: true);
    final content = jsonEncode({'c': fileCount, 't': totalSize});
    // 同一 folder 消息重发（失败重试）：清掉旧的半截传输和计数，从头收
    final staleKeys = [
      for (final e in _incomingTransfers.entries)
        if (e.value.folderMessageId == messageId) e.key,
    ];
    for (final key in staleKeys) {
      final previous = _incomingTransfers.remove(key);
      if (previous != null) await previous.abort();
    }
    _incomingFolders.remove(messageId);

    // 空目录：没有后续分片，直接算收完
    if (fileCount == 0) {
      await _db.insertMessage(MessagesCompanion(
        id: Value(messageId),
        conversationId: Value(deviceId),
        senderDeviceId: Value(senderDeviceId),
        isMe: const Value(false),
        type: const Value('folder'),
        content: Value(content),
        fileName: Value(filteredName),
        fileSize: Value(totalSize),
        filePath: Value(targetDir),
        replyToMessageId: Value(replyToMessageId),
        status: const Value('delivered'),
        timestamp: Value(timestamp),
      ));
      await _updateConversationPreview(
        deviceId,
        _mediaPreviewMarker(MessageType.folder, 'folder', filteredName),
        timestamp,
      );
      _tcpService.send(deviceId, buildDeliveryReceiptFrame(messageId: messageId));
      return;
    }
    _incomingFolders[messageId] = _IncomingFolder(
      messageId: messageId,
      conversationId: deviceId,
      senderDeviceId: senderDeviceId,
      timestamp: timestamp,
      folderName: filteredName,
      fileCount: fileCount,
      totalSize: totalSize,
      targetDir: targetDir,
    );

    await _db.insertMessage(MessagesCompanion(
      id: Value(messageId),
      conversationId: Value(deviceId),
      senderDeviceId: Value(senderDeviceId),
      isMe: const Value(false),
      type: const Value('folder'),
      content: Value(content),
      fileName: Value(filteredName),
      fileSize: Value(totalSize),
      filePath: Value(targetDir),
      replyToMessageId: Value(replyToMessageId),
      status: const Value('receiving'),
      timestamp: Value(timestamp),
    ));
    await _updateConversationPreview(
      deviceId,
      _mediaPreviewMarker(MessageType.folder, 'folder', filteredName),
      timestamp,
    );
    if (!await isConversationActive(deviceId)) {
      await _db.incrementUnreadCount(deviceId);
      await _showMessageNotification(
        senderDeviceId: senderDeviceId,
        conversationId: deviceId,
        content: _mediaPreviewMarker(MessageType.folder, 'folder', filteredName),
      );
    }
    _notifyTransferProgress(FileTransferProgress(
      messageId: messageId,
      conversationId: deviceId,
      isUpload: false,
      totalBytes: totalSize,
      transferredBytes: 0,
    ));
    // 告诉发送方：接收状态已就绪，可以开始发第一个文件
    _tcpService.send(deviceId, buildFileAckFrame(messageId: messageId));
  }

  /// 文件夹消息的本机目录：1:1 发/收都是真实目录；群里转发来的可能是
  /// tar/zip 包，解到旁边的 `<名字>_files` 目录再逐文件流式发送。
  Future<String?> _resolveFolderDir(String path, String? folderName) async {
    if (await Directory(path).exists()) return path;
    if (!await File(path).exists()) return null;
    try {
      return await FolderArchiveService()
          .ensureExtracted(path, folderName ?? p.basenameWithoutExtension(path));
    } catch (e) {
      _log.e('_resolveFolderDir: extract failed $path', e);
      return null;
    }
  }

  /// 把对端给的相对路径洗成安全的目录段：去掉空段/`.`/`..`/盘符，
  /// 防止 `../` 穿越到会话目录之外。
  String? _safeFolderRelativePath(String raw) {
    final normalized = raw.replaceAll('\\', '/');
    final segments = <String>[];
    for (final segment in normalized.split('/')) {
      final trimmed = segment.trim();
      if (trimmed.isEmpty || trimmed == '.' || trimmed == '..') continue;
      if (RegExp(r'^[a-zA-Z]:').hasMatch(trimmed)) continue;
      segments.add(trimmed);
    }
    if (segments.isEmpty) return null;
    return p.joinAll(segments);
  }



  Future<void> _handleRecallMessage(String deviceId, ProtocolFrame frame) async {
    final messageId = frame.metadata['messageId'] as String?;
    if (messageId == null) {
      _log.w('_handleRecallMessage: invalid frame from $deviceId');
      return;
    }
    _log.i('_handleRecallMessage: from=$deviceId, messageId=$messageId');
    await _db.updateMessageStatus(messageId, 'recalled');
  }

  Future<void> _handleTextMessage(String deviceId, ProtocolFrame frame) async {
    final metadata = frame.metadata;
    final messageId = metadata['messageId'] as String?;
    final senderDeviceId = metadata['senderDeviceId'] as String?;
    final timestamp = metadata['timestamp'] as int?;
    final text = metadata['text'] as String?;
    final replyToMessageId = metadata['replyToMessageId'] as String?;

    if (messageId == null || senderDeviceId == null || timestamp == null || text == null) {
      _log.w('_handleTextMessage: invalid frame from $deviceId');
      return;
    }

    _log.i('_handleTextMessage: from=$deviceId, messageId=$messageId, replyTo=$replyToMessageId');

    // 不良内容过滤（App Store 1.2）：命中敏感词替换为 *，仅过滤收到的消息
    await ContentFilterService.instance.ensureLoaded();
    final filteredText = ContentFilterService.instance.filterText(text);

    await _db.insertMessage(MessagesCompanion(
      id: Value(messageId),
      conversationId: Value(deviceId),
      senderDeviceId: Value(senderDeviceId),
      isMe: const Value(false),
      type: const Value('text'),
      content: Value(filteredText),
      replyToMessageId: Value(replyToMessageId),
      status: const Value('delivered'),
      timestamp: Value(timestamp),
    ));

    await _updateConversationPreview(deviceId, filteredText, timestamp);

    if (!await isConversationActive(deviceId)) {
      await _db.incrementUnreadCount(deviceId);
      await _showMessageNotification(
        senderDeviceId: senderDeviceId,
        conversationId: deviceId,
        content: filteredText,
      );
    } else {
      _log.d('_handleTextMessage: current conversation active, skip unread/notification');
    }

    // 发送送达回执
    _tcpService.send(deviceId, buildDeliveryReceiptFrame(messageId: messageId));
  }

  /// 接收通话记录消息（主叫同步过来的 type='call' 消息）
  Future<void> _handleCallLogMessage(String deviceId, ProtocolFrame frame) async {
    final metadata = frame.metadata;
    final messageId = metadata['messageId'] as String?;
    final senderDeviceId = metadata['senderDeviceId'] as String?;
    final timestamp = metadata['timestamp'] as int?;
    final audioOnly = metadata['audioOnly'] as bool?;
    final durationSec = metadata['durationSec'] as int?;
    final result = metadata['result'] as String?;

    if (messageId == null ||
        senderDeviceId == null ||
        timestamp == null ||
        audioOnly == null ||
        durationSec == null ||
        result == null) {
      _log.w('_handleCallLogMessage: invalid frame from $deviceId');
      return;
    }

    _log.i('_handleCallLogMessage: from=$deviceId, result=$result, duration=${durationSec}s');

    final info = CallLogInfo(
      audioOnly: audioOnly,
      durationSec: durationSec,
      result: result,
    );

    await _db.insertMessage(MessagesCompanion(
      id: Value(messageId),
      conversationId: Value(deviceId),
      senderDeviceId: Value(senderDeviceId),
      isMe: const Value(false),
      type: const Value('call'),
      content: Value(encodeCallLogContent(
        audioOnly: audioOnly,
        durationSec: durationSec,
        result: result,
      )),
      status: const Value('delivered'),
      timestamp: Value(timestamp),
    ));

    final preview = previewMarkerCall(
      audioOnly: info.audioOnly,
      durationSec: info.durationSec,
      result: info.result,
      isMe: false,
    );
    await _updateConversationPreview(deviceId, preview, timestamp);

    if (!await isConversationActive(deviceId)) {
      await _db.incrementUnreadCount(deviceId);
      await _showMessageNotification(
        senderDeviceId: senderDeviceId,
        conversationId: deviceId,
        content: preview,
      );
    }

    // 发送送达回执
    _tcpService.send(deviceId, buildDeliveryReceiptFrame(messageId: messageId));
  }

  Future<void> _handleMediaMessage(String deviceId, ProtocolFrame frame) async {
    final metadata = frame.metadata;
    final messageId = metadata['messageId'] as String?;
    final senderDeviceId = metadata['senderDeviceId'] as String?;
    final timestamp = metadata['timestamp'] as int?;
    final fileName = metadata['fileName'] as String?;
    final fileSize = metadata['fileSize'] as int?;
    final replyToMessageId = metadata['replyToMessageId'] as String?;
    final folderFileCount = metadata['folderFileCount'] as int?;

    if (messageId == null ||
        senderDeviceId == null ||
        timestamp == null ||
        fileName == null ||
        fileSize == null) {
      _log.w('_handleMediaMessage: invalid frame from $deviceId');
      return;
    }

    _log.i('_handleMediaMessage: from=$deviceId, type=${frame.type.name}, messageId=$messageId, '
        'file=$fileName, size=$fileSize, replyTo=$replyToMessageId');

    // 文件名也是自报 UGC，先过滤再入库/预览/保存/通知（App Store 1.2）
    final filteredFileName =
        await ContentFilterService.instance.filterTextAsync(fileName);

    final typeString = switch (frame.type) {
      MessageType.image => 'image',
      MessageType.audio => 'audio',
      MessageType.file => 'file',
      MessageType.folder => 'folder',
      _ => 'file',
    };

    // 文件夹消息把文件数编码进 content，气泡据此显示"N 个文件"
    String contentFor(String name) => typeString == 'folder'
        ? jsonEncode({'c': folderFileCount ?? 0})
        : name;

    // 接收前确认仅针对文件/文件夹消息（图片/语音自动收，聊天体验不中断）；
    // 单帧文件字节已到达：拒绝则丢弃不落盘，落库 rejected 占位消息
    if ((typeString == 'file' || typeString == 'folder') &&
        !await _settingsService.getAutoAcceptFiles()) {
      final accepted = await _requestFileAcceptance(FileReceiveRequest(
        messageId: messageId,
        conversationId: deviceId,
        senderDeviceId: senderDeviceId,
        senderName: await _resolvePeerName(senderDeviceId),
        fileName: filteredFileName,
        fileSize: fileSize,
      ));
      if (!accepted) {
        _log.i('_handleMediaMessage: $messageId rejected by user');
        await _db.insertMessage(MessagesCompanion(
          id: Value(messageId),
          conversationId: Value(deviceId),
          senderDeviceId: Value(senderDeviceId),
          isMe: const Value(false),
          type: Value(typeString),
          content: Value(contentFor(filteredFileName)),
          fileName: Value(filteredFileName),
          fileSize: Value(fileSize),
          replyToMessageId: Value(replyToMessageId),
          status: const Value('rejected'),
          timestamp: Value(timestamp),
        ));
        await _updateConversationPreview(
          deviceId,
          _mediaPreviewMarker(frame.type, typeString, filteredFileName),
          timestamp,
        );
        if (!await isConversationActive(deviceId)) {
          await _db.incrementUnreadCount(deviceId);
        }
        _tcpService.send(deviceId, buildDeliveryReceiptFrame(messageId: messageId));
        return;
      }
    }

    final localPath = await _fileStorageService.saveReceivedFile(
      deviceId,
      filteredFileName,
      frame.payload,
    );
    _log.i('_handleMediaMessage: saved to $localPath');

    await _db.insertMessage(MessagesCompanion(
      id: Value(messageId),
      conversationId: Value(deviceId),
      senderDeviceId: Value(senderDeviceId),
      isMe: const Value(false),
      type: Value(typeString),
      content: Value(contentFor(filteredFileName)),
      fileName: Value(filteredFileName),
      fileSize: Value(fileSize),
      audioDurationSeconds:
          Value(metadata['audioDurationSeconds'] as int?),
      filePath: Value(localPath),
      replyToMessageId: Value(replyToMessageId),
      status: const Value('delivered'),
      timestamp: Value(timestamp),
    ));

    await _updateConversationPreview(
      deviceId,
      _mediaPreviewMarker(frame.type, typeString, filteredFileName),
      timestamp,
    );

    if (!await isConversationActive(deviceId)) {
      await _db.incrementUnreadCount(deviceId);
      await _showMessageNotification(
        senderDeviceId: senderDeviceId,
        conversationId: deviceId,
        content: _mediaPreviewMarker(frame.type, typeString, filteredFileName),
      );
    } else {
      _log.d('_handleMediaMessage: current conversation active, skip unread/notification');
    }

    // 发送送达回执
    _tcpService.send(deviceId, buildDeliveryReceiptFrame(messageId: messageId));
  }

  /// 会话列表里的媒体消息摘要标记（不落具体语言文本，展示时按当前语言
  /// 解析，见 utils/conversation_preview.dart）。
  /// 图片/语音不带文件名；文件带文件名（有识别价值，且绝不带路径）。
  /// 从文件夹消息的 content JSON 里取文件数；解析失败按 0 处理
  int _folderCountFromContent(String? content) {
    if (content == null || content.isEmpty) return 0;
    try {
      final map = jsonDecode(content) as Map<String, dynamic>;
      return (map['c'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  String _mediaPreviewMarker(MessageType type, String typeString, String fileName) {
    // 兜底去掉目录分隔符：摘要里只出现文件名，绝不出现路径。
    final baseName = fileName.split('/').last.split('\\').last;
    return switch (type) {
      MessageType.image => previewMarkerImage(),
      MessageType.audio => previewMarkerAudio(),
      // 文件夹消息摘要沿用文件标记（展示文件夹名）
      MessageType.folder => previewMarkerFile(baseName),
      _ => previewMarkerFile(baseName),
    };
  }

  Future<void> _updateConversationPreview(
    String deviceId,
    String preview,
    int timestamp,
  ) async {
    final onlineDevice = _getOnlineDevice(deviceId);
    final existing = await (_db.select(_db.conversations)
          ..where((c) => c.id.equals(deviceId)))
        .getSingleOrNull();

    // 本地备注优先于对方昵称，避免收消息把备注冲掉
    final known = await _db.getKnownDevice(deviceId);
    final remark = known?.remark;
    final displayName = (remark != null && remark.isNotEmpty)
        ? remark
        : (onlineDevice?.displayName ?? existing?.displayName ?? trService('user'));

    await _db.upsertConversation(ConversationsCompanion(
      id: Value(deviceId),
      displayName: Value(displayName),
      lastMessagePreview: Value(preview),
      updatedAt: Value(timestamp),
    ));
  }

  Future<void> _upsertKnownDevice(
    String deviceId,
    String displayName, {
    DateTime? seenAt,
    String? platform,
    String? deviceName,
  }) async {
    final name = displayName.isNotEmpty ? displayName : trService('user');
    await _db.upsertKnownDevice(KnownDevicesCompanion(
      id: Value(deviceId),
      displayName: Value(name),
      lastSeenAt: Value((seenAt ?? DateTime.now()).millisecondsSinceEpoch),
      // 对端是老版本广播包不带这些字段时保留已有值，不用 null 覆盖
      platform: platform != null ? Value(platform) : const Value.absent(),
      deviceName: deviceName != null ? Value(deviceName) : const Value.absent(),
    ));
  }

  /// 已处理过的设备信息快照，用于广播去抖：
  /// 只有新设备或字段变化时才写库/通知 UI，避免每轮广播都写 DB
  final Map<String, OnlineDevice> _seenDevices = {};

  /// 设备关键字段是否变化（新设备也算变化）
  bool _deviceInfoChanged(OnlineDevice device) {
    final prev = _seenDevices[device.deviceId];
    if (prev == null) return true;
    return prev.displayName != device.displayName ||
        prev.ip != device.ip ||
        prev.port != device.port ||
        prev.platform != device.platform ||
        prev.deviceName != device.deviceName ||
        prev.isRelayed != device.isRelayed ||
        prev.site != device.site;
  }

  Future<void> _onDeviceFound(OnlineDevice device) async {
    // 头像版本变新 → 调度拉取（放在去抖之前：即使设备信息无变化，
    // 之前拉取失败的也能靠后续广播重新调度）
    _maybeScheduleAvatarPull(device);

    // 每个广播包都尝试连接（幂等，已连接时直接返回）：这是断线重连的触发点
    await _tcpService.connect(device);

    // 设备信息没有变化时跳过 DB 写入和 UI 通知，消除广播带来的写入放大
    if (!_deviceInfoChanged(device)) return;
    _seenDevices[device.deviceId] = device;

    _log.i('_onDeviceFound: ${device.deviceId} @ ${device.ip}:${device.port} (${device.displayName})');
    await _upsertKnownDevice(
      device.deviceId,
      device.displayName,
      platform: device.platform,
      deviceName: device.deviceName,
    );
    // 有本地备注时会话显示名保持备注（upsert 不动 remark 列，可直接读）
    final known = await _db.getKnownDevice(device.deviceId);
    final remark = known?.remark;
    await _db.updateConversationDisplayName(
      device.deviceId,
      (remark != null && remark.isNotEmpty) ? remark : device.displayName,
    );
    _notifyOnlineDevices();
  }

  void _onDeviceLost(String deviceId) {
    _log.i('_onDeviceLost: $deviceId');
    _seenDevices.remove(deviceId);
    _notifyOnlineDevices();
  }

  void _onConnected(OnlineDevice device) async {
    _log.i('_onConnected: ${device.deviceId} @ ${device.ip}:${device.port}');
    await _upsertKnownDevice(
      device.deviceId,
      device.displayName,
      platform: device.platform,
      deviceName: device.deviceName,
    );
    // 重发该设备的 pending 消息
    final pending = await _db.getPendingMessages(device.deviceId);
    _log.i('_onConnected: ${pending.length} pending messages for ${device.deviceId}');
    for (final msg in pending) {
      // 单条重发失败（连接中途断开、分片 flush 抛错等）不能中断其余
      // pending 消息；失败消息保持 failed，由重连/重试定时器再补发
      try {
        await _resendMessageToDevice(msg, device);
        await _db.updateMessageStatus(msg.id, 'sent');
        _log.i('_onConnected: resent pending message ${msg.id}');
      } catch (e) {
        _log.e('_onConnected: resend ${msg.id} failed', e);
        await _db.updateMessageStatus(msg.id, 'failed');
      }
    }
  }

  void _onDisconnected(String deviceId) {
    _log.i('_onDisconnected: $deviceId');
    // 连接断开时把"已发未送达"的消息降级回 pending：
    // socket.add 写入半开连接不会报错，这些消息对方可能根本没收到，
    // 等重连后由 _onConnected/重试定时器补发（接收端按 messageId 去重）。
    unawaited(_db.downgradeUndeliveredToPending(deviceId));
    _notifyOnlineDevices();
  }

  /// 查询在线设备（CallService / UI 用）
  OnlineDevice? getOnlineDevice(String deviceId) => _getOnlineDevice(deviceId);

  OnlineDevice? _getOnlineDevice(String deviceId) {
    try {
      return _discoveryService.onlineDevices.firstWhere(
        (d) => d.deviceId == deviceId,
      );
    } catch (e) {
      return null;
    }
  }

  Future<void> _showMessageNotification({
    required String senderDeviceId,
    required String conversationId,
    required String content,
  }) async {
    final isMuted = await _settingsService.isConversationMuted(conversationId);
    if (isMuted) {
      _log.d('_showMessageNotification: conversation $conversationId is muted');
      return;
    }

    final onlineDevice = _getOnlineDevice(conversationId);
    // 昵称是自报 UGC，通知标题也过一遍不良内容过滤（App Store 1.2）
    final rawTitle = onlineDevice?.displayName ?? senderDeviceId;
    final title = await ContentFilterService.instance
        .filterTextAsync(rawTitle);
    final badgeCount = await _db.getTotalUnreadCount();
    await NotificationService().showMessageNotification(
      id: NotificationService.notificationIdFor(conversationId),
      title: title,
      body: trServicePreview(content),
      payload: conversationId,
      badgeCount: badgeCount,
    );
  }

  void _notifyOnlineDevices() {
    _onlineDevicesController?.add(
      List.unmodifiable(_discoveryService.onlineDevices),
    );
  }

  void _notifyTransferProgress(FileTransferProgress progress) {
    _transferProgressController?.add(progress);
  }
}

/// "正在输入"事件：[isTyping] 为 true 表示收到 typing 帧，
/// false 表示收到对方消息（应立即结束"正在输入"展示）。
class TypingEvent {
  final String deviceId;
  final bool isTyping;

  const TypingEvent(this.deviceId, this.isTyping);
}

/// 身份异常告警：已信任设备的握手公钥与本地信任 pin 不一致
///（可能是冒充/中间人，也可能是对方重装后换了身份——但重装会产生新
/// deviceId 而非同 deviceId 换公钥，所以同 deviceId 公钥变更必须人工核对）
class IdentityAlert {
  /// 对方 deviceId（= 公钥指纹，前 8 位可用于口头核对）
  final String deviceId;

  /// 对方此次握手出示的公钥（base64），接受新身份时用于更新 pin
  final String publicKey;

  /// 本地记录的昵称（仅供参考：昵称由对方自报，不能作为核对依据）
  final String? displayName;

  const IdentityAlert({
    required this.deviceId,
    required this.publicKey,
    this.displayName,
  });
}

/// 文件接收确认请求（接收方关闭"自动接收文件"后，UI 弹窗展示用）
class FileReceiveRequest {
  final String messageId;
  final String conversationId;
  final String senderDeviceId;
  final String senderName;
  final String fileName;
  final int fileSize;

  const FileReceiveRequest({
    required this.messageId,
    required this.conversationId,
    required this.senderDeviceId,
    required this.senderName,
    required this.fileName,
    required this.fileSize,
  });
}

/// 发送文件时对方明确拒收（区别于网络失败：消息状态置 rejected 而非 failed）
class _FileRejectedException implements Exception {
  const _FileRejectedException();
}

/// 正在接收的文件夹消息状态。子文件不单独落库，收齐后整条消息 delivered。
class _IncomingFolder {
  final String messageId;
  final String conversationId;
  final String senderDeviceId;
  final int timestamp;
  final String folderName;
  final int fileCount;
  final int totalSize;
  final String targetDir;

  int receivedFiles = 0;
  int receivedBytes = 0;
  DateTime lastActivity = DateTime.now();

  _IncomingFolder({
    required this.messageId,
    required this.conversationId,
    required this.senderDeviceId,
    required this.timestamp,
    required this.folderName,
    required this.fileCount,
    required this.totalSize,
    required this.targetDir,
  });
}
