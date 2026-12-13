import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wflanchat/models/turn_server.dart';
import 'package:wflanchat/services/settings_service.dart';

void main() {
  group('TurnServer.isValidUrl', () {
    test('接受常见 TURN/STUN 地址', () {
      expect(TurnServer.isValidUrl('turn:turn.example.com:3478'), isTrue);
      expect(TurnServer.isValidUrl('turns:turn.example.com:5349'), isTrue);
      expect(TurnServer.isValidUrl('stun:stun.example.com:3478'), isTrue);
      expect(
        TurnServer.isValidUrl('turn:turn.example.com:3478?transport=tcp'),
        isTrue,
      );
      expect(TurnServer.isValidUrl('turn:192.168.1.10:3478'), isTrue);
      expect(TurnServer.isValidUrl('turn:[::1]:3478'), isTrue);
      expect(TurnServer.isValidUrl('  turn:turn.example.com:3478  '), isTrue);
    });

    test('拒绝非法地址', () {
      expect(TurnServer.isValidUrl(''), isFalse);
      expect(TurnServer.isValidUrl('turn.example.com:3478'), isFalse);
      expect(TurnServer.isValidUrl('http://turn.example.com:3478'), isFalse);
      expect(TurnServer.isValidUrl('turn:'), isFalse);
      expect(TurnServer.isValidUrl('turn:host:port'), isFalse);
      expect(TurnServer.isValidUrl('turn:host:999999'), isFalse);
    });
  });

  group('TurnServer 序列化', () {
    test('toIceServer 只带非空凭据', () {
      const noAuth = TurnServer(url: 'turn:a.com:3478');
      expect(noAuth.toIceServer(), {'urls': 'turn:a.com:3478'});

      const withAuth = TurnServer(
        url: 'turn:a.com:3478',
        username: 'u',
        credential: 'p',
      );
      expect(withAuth.toIceServer(), {
        'urls': 'turn:a.com:3478',
        'username': 'u',
        'credential': 'p',
      });
    });

    test('toJson / fromJson 往返一致', () {
      const server = TurnServer(
        url: 'turns:a.com:5349',
        username: 'user',
        credential: 'secret',
      );
      final restored = TurnServer.fromJson(server.toJson());
      expect(restored, server);
    });

    test('copyWith 只改指定字段', () {
      const server = TurnServer(url: 'turn:a.com:3478', username: 'u');
      final updated = server.copyWith(credential: 'p');
      expect(updated.url, server.url);
      expect(updated.username, 'u');
      expect(updated.credential, 'p');
    });

    test('相等性按三个字段判断', () {
      const a = TurnServer(url: 'turn:a.com:3478', username: 'u');
      const b = TurnServer(url: 'turn:a.com:3478', username: 'u');
      const c = TurnServer(url: 'turn:b.com:3478', username: 'u');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });
  });

  group('SettingsService TURN 持久化', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('保存后可读回，顺序与字段一致', () async {
      const servers = [
        TurnServer(url: 'turn:a.com:3478', username: 'u', credential: 'p'),
        TurnServer(url: 'stun:b.com:3478'),
      ];
      await SettingsService().setTurnServers(servers);
      final loaded = await SettingsService().getTurnServers();
      expect(loaded, servers);
    });

    test('清空配置后返回空列表', () async {
      await SettingsService().setTurnServers(const [
        TurnServer(url: 'turn:a.com:3478'),
      ]);
      await SettingsService().setTurnServers(const []);
      expect(await SettingsService().getTurnServers(), isEmpty);
    });

    test('存储内容损坏时返回空列表而不是抛异常', () async {
      SharedPreferences.setMockInitialValues({
        'wflanchat_turn_servers': 'not-json',
      });
      expect(await SettingsService().getTurnServers(), isEmpty);
    });
  });
}
