import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/models/turn_server.dart';
import 'package:wflanchat/utils/ice_servers.dart';

void main() {
  test('空配置返回空列表（局域网直连）', () {
    expect(buildIceServers(const []), isEmpty);
  });

  test('只保留合法地址，并转成 iceServers 结构', () {
    const servers = [
      TurnServer(url: 'turn:a.com:3478', username: 'u', credential: 'p'),
      TurnServer(url: 'bad-url'),
      TurnServer(url: 'stun:b.com:3478'),
      TurnServer(url: ''),
    ];
    final ice = buildIceServers(servers);
    expect(ice, [
      {'urls': 'turn:a.com:3478', 'username': 'u', 'credential': 'p'},
      {'urls': 'stun:b.com:3478'},
    ]);
  });

  test('多个 TURN 按配置顺序全部保留', () {
    const servers = [
      TurnServer(url: 'turn:a.com:3478', username: 'u1', credential: 'p1'),
      TurnServer(url: 'turns:b.com:5349', username: 'u2', credential: 'p2'),
    ];
    final ice = buildIceServers(servers);
    expect(ice.length, 2);
    expect(ice[1]['urls'], 'turns:b.com:5349');
  });
}
