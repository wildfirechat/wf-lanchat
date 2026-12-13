/// 在线设备信息
class OnlineDevice {
  /// 对方 deviceId
  final String deviceId;

  /// 对方展示名
  final String displayName;

  /// 对方 IP 地址
  final String ip;

  /// 对方 TCP 端口
  final int port;

  /// 对方平台与系统版本（旧版本对端的广播包不带此字段，为 null）
  final String? platform;

  /// 对方设备名（取自对端系统信息，不可修改；旧版本广播包不带则为 null）
  final String? deviceName;

  /// 最后收到广播的时间
  DateTime lastSeenAt;

  /// 对方头像版本号（旧版本广播包不带则为 0，视为无头像）
  final int avatarVersion;

  /// 是否经局域网中继（relay agent 的合成广播带 `_relay:true`；
  /// 同局域网直连设备为 false）
  final bool isRelayed;

  /// 来源网络名（relay agent 合成广播里的 `site` 字段；
  /// 直连设备为 null）
  final String? site;

  OnlineDevice({
    required this.deviceId,
    required this.displayName,
    required this.ip,
    required this.port,
    this.platform,
    this.deviceName,
    required this.lastSeenAt,
    this.avatarVersion = 0,
    this.isRelayed = false,
    this.site,
  });

  @override
  String toString() {
    return 'OnlineDevice(deviceId: $deviceId, displayName: $displayName, ip: $ip, '
        'port: $port, platform: $platform, relayed: $isRelayed, site: $site)';
  }
}
