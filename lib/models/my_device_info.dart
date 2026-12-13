/// 本设备信息
class MyDeviceInfo {
  /// 安装级唯一设备标识，UUID 格式
  final String deviceId;

  /// 用户可修改的展示名（昵称）
  String displayName;

  /// 设备名：取自本机系统信息（型号/计算机名），不可修改
  final String deviceName;

  /// 平台与系统版本描述，如 "macOS 14.5.0" / "Android 14 (SDK 34)"
  final String platform;

  /// 首次生成 deviceId 的时间
  final DateTime createdAt;

  /// 头像版本号：每次设置/清空头像 +1，随广播发出，对端按版本拉取
  int avatarVersion;

  MyDeviceInfo({
    required this.deviceId,
    required this.displayName,
    required this.deviceName,
    required this.platform,
    required this.createdAt,
    this.avatarVersion = 0,
  });

  @override
  String toString() {
    return 'MyDeviceInfo(deviceId: $deviceId, displayName: $displayName, deviceName: $deviceName, platform: $platform)';
  }
}
