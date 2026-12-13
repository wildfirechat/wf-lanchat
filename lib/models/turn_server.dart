/// TURN / STUN 服务器配置项。
///
/// 用于音视频通话的 ICE 服务器列表：同一局域网内通话不需要配置；
/// 跨网络（跨 NAT）通话需要配置 TURN 服务地址与凭据。
class TurnServer {
  /// 服务地址，如 `turn:turn.example.com:3478`、
  /// `turns:turn.example.com:5349?transport=tcp`、`stun:stun.example.com:3478`
  final String url;

  /// 长期凭据用户名（可选；STUN 不需要）
  final String username;

  /// 长期凭据密码（可选）
  final String credential;

  const TurnServer({
    required this.url,
    this.username = '',
    this.credential = '',
  });

  /// ICE 服务器 URL 的宽松校验：必须带 turn:/turns:/stun:/stuns: 前缀，
  /// 且带主机部分（IPv4/域名/IPv6 方括号写法均可，端口与查询参数可选）。
  static final RegExp _urlPattern = RegExp(
    r'^(turns?|stuns?):(\[[0-9a-fA-F:.]+\]|[^:/\s?#]+)(:\d{1,5})?(\?[^\s]*)?$',
  );

  static bool isValidUrl(String value) => _urlPattern.hasMatch(value.trim());

  bool get isValid => isValidUrl(url);

  /// 转成 flutter_webrtc / WebRTC 的 `iceServers` 条目
  Map<String, dynamic> toIceServer() => {
        'urls': url.trim(),
        if (username.isNotEmpty) 'username': username,
        if (credential.isNotEmpty) 'credential': credential,
      };

  Map<String, dynamic> toJson() => {
        'url': url,
        'username': username,
        'credential': credential,
      };

  factory TurnServer.fromJson(Map<String, dynamic> json) => TurnServer(
        url: json['url'] as String? ?? '',
        username: json['username'] as String? ?? '',
        credential: json['credential'] as String? ?? '',
      );

  TurnServer copyWith({String? url, String? username, String? credential}) =>
      TurnServer(
        url: url ?? this.url,
        username: username ?? this.username,
        credential: credential ?? this.credential,
      );

  @override
  bool operator ==(Object other) =>
      other is TurnServer &&
      other.url == url &&
      other.username == username &&
      other.credential == credential;

  @override
  int get hashCode => Object.hash(url, username, credential);

  @override
  String toString() =>
      'TurnServer(url: $url, username: $username, credential: ${credential.isEmpty ? '' : '***'})';
}
