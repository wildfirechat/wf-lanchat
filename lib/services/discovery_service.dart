import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../l10n/service_strings.dart';
import '../models/my_device_info.dart';
import '../models/online_device.dart';
import '../utils/logger.dart';

/// 设备发现服务
class DiscoveryService {
  static const int defaultBroadcastPort = 9877;
  // 广播周期 10 秒：降低大规模部署时的广播流量（原来 2 秒一次，
  // N 台设备同网段时 Wi-Fi 空口被广播帧大量占用）。
  static const Duration broadcastInterval = Duration(seconds: 10);
  // 离线判定取 3 倍广播周期，容忍偶发丢包
  static const Duration deviceTimeout = Duration(seconds: 30);
  static const Duration cleanupInterval = Duration(seconds: 5);

  final _log = Logger('DiscoveryService');
  final MyDeviceInfo myDeviceInfo;
  // 后台/前台切换时 TCP 端口可能重绑变化，恢复时由 ChatService 更新
  int tcpPort;
  final int broadcastPort;

  RawDatagramSocket? _socket;
  Timer? _broadcastTimer;
  Timer? _cleanupTimer;
  final Map<String, OnlineDevice> _onlineDevices = {};

  final void Function(OnlineDevice device)? onDeviceFound;
  final void Function(String deviceId)? onDeviceLost;

  DiscoveryService({
    required this.myDeviceInfo,
    required this.tcpPort,
    this.broadcastPort = defaultBroadcastPort,
    this.onDeviceFound,
    this.onDeviceLost,
  });

  List<OnlineDevice> get onlineDevices => _onlineDevices.values.toList();

  Future<void> start() async {
    _log.i('start: binding UDP port $broadcastPort');
    _running = true;
    _socket = await _bindDatagramSocket(broadcastPort);
    _socket!.broadcastEnabled = true;
    _attachListener(_socket!);

    _broadcastTimer = Timer.periodic(broadcastInterval, (_) => _broadcast());
    _cleanupTimer = Timer.periodic(cleanupInterval, (_) => _cleanupOfflineDevices());

    unawaited(_logNetworkInterfaces());
    unawaited(_broadcast());
    _log.i('start: discovery service started');
  }

  /// 重新绑定 UDP socket（socket 被回收后由广播周期自动重试自愈）
  Future<void> _rebind() async {
    try {
      final socket = await _bindDatagramSocket(broadcastPort);
      socket.broadcastEnabled = true;
      _attachListener(socket);
      _socket = socket;
      _broadcastErrorLogged = false;
      unawaited(_logNetworkInterfaces());
      unawaited(_broadcast());
      _log.i('_rebind: discovery socket ready');
    } catch (e) {
      // 网络还没就绪（Wi-Fi 重连中）：下个广播周期自动重试
      _log.w('_rebind: bind failed ($e)，将自动重试');
    }
  }

  /// 给 socket 挂监听。onError/onDone 都必须触发重绑：
  /// socket 被系统回收或网络切换后流会出错/结束，但字段仍非空，
  /// 不重绑就永远收不到广播（对端 30s 超时全部离线，重启应用才恢复）。
  void _attachListener(RawDatagramSocket socket) {
    socket.listen(
      _handlePacket,
      onError: (e) {
        _log.w('datagram socket error: $e，准备重绑');
        _scheduleRebind();
      },
      onDone: () {
        _log.w('datagram socket closed (onDone)，准备重绑');
        _scheduleRebind();
      },
    );
  }

  bool _running = false;
  bool _rebinding = false;

  /// 触发重绑：停掉旧 socket 后重建。onError/onDone 可能连续触发，
  /// 用 _rebinding 去重；stop() 后旧 socket 的 onDone 会晚到，
  /// 用 _running 挡掉，避免停止后又偷偷重绑。
  void _scheduleRebind() {
    if (!_running || _rebinding) return;
    _rebinding = true;
    final old = _socket;
    _socket = null;
    old?.close();
    _rebind().whenComplete(() => _rebinding = false);
  }

  /// 打印本机 IPv4 接口（诊断"无法发现设备"时用：确认真机 Wi-Fi 是否拿到 IP）
  Future<void> _logNetworkInterfaces() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      if (interfaces.isEmpty) {
        _log.w('network interfaces: no IPv4 interface up（Wi-Fi 可能未连接）');
      }
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          _log.i('network interface: ${iface.name} ${addr.address}');
        }
      }
    } catch (e) {
      _log.w('list network interfaces failed: $e');
    }
  }

  /// 广播目标地址：受限广播 255.255.255.255 + 每个本地 IPv4 接口的
  /// 子网定向广播 x.x.x.255（按 /24 估算；部分平台对受限广播无路由，
  /// 定向广播按单播路由转发，常能绕过 errno 65）
  Future<List<InternetAddress>> _broadcastTargets() async {
    final targets = <String>{'255.255.255.255'};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (addr.isLoopback) continue;
          final parts = addr.address.split('.');
          if (parts.length == 4) {
            targets.add('${parts[0]}.${parts[1]}.${parts[2]}.255');
          }
        }
      }
    } catch (_) {}
    return targets.map(InternetAddress.new).toList();
  }

  Future<RawDatagramSocket> _bindDatagramSocket(int port) async {
    try {
      return await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
        reusePort: true,
      );
    } on SocketException catch (e) {
      _log.w('_bindDatagramSocket: reusePort failed ($e), fallback to reuseAddress only');
      return RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
      );
    }
  }

  void stop() {
    _log.i('stop: discovery service stopping');
    _running = false;
    _broadcastOfflineSync();
    _broadcastTimer?.cancel();
    _cleanupTimer?.cancel();
    _socket?.close();
    _onlineDevices.clear();
    _log.i('stop: discovery service stopped');
  }

  /// 最近一次周期广播解析出的目标地址。退后台的下线通知必须同步发出，
  /// 等不起 NetworkInterface.list 的异步往返（iOS 挂起进程前窗口极短，
  /// await 一让出事件循环，包就可能永远发不出去）
  List<InternetAddress> _lastTargets = [InternetAddress('255.255.255.255')];

  /// 新上线设备的回告广播延迟随机源（0~1.5s，防多设备同刻广播）
  final Random _announceRandom = Random();

  /// 广播发送失败时是否已记录过日志（避免每个周期刷错误日志）
  bool _broadcastErrorLogged = false;

  /// 同步发送下线通知：用缓存的广播目标，全程无异步等待，
  /// 在 stop() 的同一事件循环轮次把包交给系统
  void _broadcastOfflineSync() {
    final socket = _socket;
    if (socket == null) return;
    final data = utf8.encode(jsonEncode({
      'deviceId': myDeviceInfo.deviceId,
      'displayName': myDeviceInfo.displayName,
      'port': tcpPort,
      'offline': true,
    }));
    var sent = 0;
    // 多发几次提高 UDP 不可靠环境下的到达率
    for (var i = 0; i < 3; i++) {
      for (final target in _lastTargets) {
        try {
          sent += socket.send(data, target, broadcastPort) > 0 ? 1 : 0;
        } catch (_) {}
      }
    }
    _log.i('_broadcastOfflineSync: sent to $sent targets');
  }

  /// 在线通告 payload（周期广播与新设备上线时的单播回告共用）
  List<int> _buildOnlineAnnouncement() {
    return utf8.encode(jsonEncode({
      'deviceId': myDeviceInfo.deviceId,
      'displayName': myDeviceInfo.displayName,
      'deviceName': myDeviceInfo.deviceName,
      'port': tcpPort,
      'platform': myDeviceInfo.platform,
      'avatarVersion': myDeviceInfo.avatarVersion,
    }));
  }

  /// 立即广播一次（昵称/头像等本机信息变更后调用，让对端尽快感知）
  Future<void> broadcastNow() => _broadcast();

  Future<void> _broadcast() async {
    // socket 被回收（iOS 后台挂起）且尚未重绑成功时，先尝试重绑
    if (_socket == null) {
      await _rebind();
      if (_socket == null) return;
    }
    final data = _buildOnlineAnnouncement();
    final targets = await _broadcastTargets();
    // 缓存起来：退后台的下线通知用这个快照同步发送，不能再等异步解析
    _lastTargets = targets;
    var sent = 0;
    for (final target in targets) {
      sent = _trySend(data, target) > 0 ? sent + 1 : sent;
    }
    if (sent > 0) {
      _log.d('_broadcast: sent to $sent/${targets.length} targets');
    }
  }

  /// 发送广播包；Wi-Fi 未连接/仅蜂窝网络时广播地址无路由
  /// （真机 errno 65），失败只记日志不抛出，网络恢复后自动重试。
  /// 返回发送成功的字节数，失败返回 0。
  int _trySend(List<int> data, InternetAddress target) {
    try {
      final sent = _socket?.send(data, target, broadcastPort) ?? 0;
      if (sent > 0 && _broadcastErrorLogged) {
        _log.i('_trySend: broadcast recovered');
        _broadcastErrorLogged = false;
      }
      return sent;
    } catch (e) {
      // 不限制为 SocketException：部分平台无路由时抛出的可能是
      // 其它错误类型，广播失败一律只记日志，绝不影响启动与运行。
      if (!_broadcastErrorLogged) {
        _broadcastErrorLogged = true;
        _log.w('_trySend: broadcast to ${target.address} failed ($e)，将自动重试');
      }
      return 0;
    }
  }

  /// 解析合成广播的 `site`（来源网络名）：非字符串/空白一律视为 null，
  /// 避免中继 agent 版本差异导致整个广播包被当作非法包丢弃。
  static String? _parseSite(Object? raw) {
    if (raw is! String) return null;
    final value = raw.trim();
    return value.isEmpty ? null : value;
  }

  void _handlePacket(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;

    final datagram = _socket?.receive();
    if (datagram == null) return;

    try {
      final json = jsonDecode(utf8.decode(datagram.data)) as Map<String, dynamic>;
      final deviceId = json['deviceId'] as String?;
      if (deviceId == null || deviceId == myDeviceInfo.deviceId) return;

      final isOffline = json['offline'] == true;
      if (isOffline) {
        if (_onlineDevices.containsKey(deviceId)) {
          _onlineDevices.remove(deviceId);
          _log.i('_handlePacket: device $deviceId announced offline');
          onDeviceLost?.call(deviceId);
        }
        return;
      }

      final now = DateTime.now();

      final device = OnlineDevice(
        deviceId: deviceId,
        displayName: (json['displayName'] as String?)?.isNotEmpty == true
            ? json['displayName'] as String
            : trService('user'),
        ip: datagram.address.address,
        port: json['port'] as int? ?? 0,
        platform: json['platform'] as String?,
        deviceName: json['deviceName'] as String?,
        lastSeenAt: now,
        // 旧版本广播包不带头像版本，按 0（无头像）处理
        avatarVersion: json['avatarVersion'] as int? ?? 0,
        // 局域网中继 agent 的合成广播带 _relay:true 与 site（来源网络名）；
        // 普通设备广播没有这两个字段，未知/类型不符的字段一律忽略（向后兼容）。
        isRelayed: json['_relay'] == true,
        site: _parseSite(json['site']),
      );

      // 之前记录为离线（或首次发现）：立即向它单播回告自己在线，
      // 对方不用等下一个 10s 广播周期就能发现本机，双向发现收敛更快。
      // 用单播而不是广播：目标是确定的，不增加网段广播流量。
      final wasOffline = !_onlineDevices.containsKey(deviceId);

      _onlineDevices[deviceId] = device;
      onDeviceFound?.call(device);

      if (wasOffline) {
        final sent = _trySend(_buildOnlineAnnouncement(), datagram.address);
        if (sent > 0) {
          _log.d('_handlePacket: $deviceId 由离线转上线，已单播回告本机在线');
        }
        // 对方刚上线，其 socket 可能尚未就绪，单播回告可能丢失；
        // 0~1.5s 随机延迟后再广播一次上线通告，让新上线设备尽快发现本机。
        // 随机化避免多台设备同时收到上线包后同刻广播造成瞬时拥塞。
        Timer(Duration(milliseconds: _announceRandom.nextInt(1500)), () {
          if (_running) unawaited(_broadcast());
        });
      }
    } catch (e) {
      _log.w('_handlePacket: invalid packet ($e)');
    }
  }

  /// 立即将设备标记为离线（TCP/回执层面判定对方实际已下线时调用，
  /// 不等 30s 广播超时）。若对方其实在线，下一个广播周期会重新发现。
  void markOffline(String deviceId) {
    if (_onlineDevices.remove(deviceId) != null) {
      _log.i('markOffline: $deviceId 被立即标记为离线');
      onDeviceLost?.call(deviceId);
    }
  }

  void _cleanupOfflineDevices() {
    final now = DateTime.now();
    final toRemove = <String>[];

    for (final entry in _onlineDevices.entries) {
      if (now.difference(entry.value.lastSeenAt) > deviceTimeout) {
        toRemove.add(entry.key);
      }
    }

    for (final deviceId in toRemove) {
      _onlineDevices.remove(deviceId);
      _log.i('_cleanupOfflineDevices: device $deviceId offline');
      onDeviceLost?.call(deviceId);
    }
  }
}
