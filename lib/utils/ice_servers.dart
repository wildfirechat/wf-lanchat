import '../models/turn_server.dart';

/// 把设置里的 TURN/STUN 服务器列表转换成 WebRTC 的 `iceServers`。
///
/// - 过滤掉地址非法的条目（用户手输可能有误）；
/// - 无用户名/密码的条目只带 `urls`（STUN 或允许匿名 TURN 的场景）；
/// - 返回空列表表示没有配置，通话保持局域网直连行为。
List<Map<String, dynamic>> buildIceServers(List<TurnServer> servers) {
  return servers
      .where((server) => server.isValid)
      .map((server) => server.toIceServer())
      .toList(growable: false);
}
