import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wflanchat/services/settings_service.dart';
import 'package:wflanchat/ui/widgets/turn_server_editor.dart';

Widget _wrap(Widget child) {
  return ProviderScope(
    child: MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('添加并保存多条 TURN 服务器', (tester) async {
    await tester.pumpWidget(_wrap(const TurnServerEditor()));
    await tester.pumpAndSettle();

    // 初始为空，不应有输入框
    expect(find.byType(TextField), findsNothing);

    // 添加两条
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(3));

    await tester.enterText(
        find.byType(TextField).at(0), 'turn:turn.example.com:3478');
    await tester.enterText(find.byType(TextField).at(1), 'user');
    await tester.enterText(find.byType(TextField).at(2), 'pass');

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(6));
    await tester.enterText(
        find.byType(TextField).at(3), 'stun:stun.example.com:3478');

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    final saved = await SettingsService().getTurnServers();
    expect(saved.length, 2);
    expect(saved[0].url, 'turn:turn.example.com:3478');
    expect(saved[0].username, 'user');
    expect(saved[0].credential, 'pass');
    expect(saved[1].url, 'stun:stun.example.com:3478');
    expect(saved[1].username, isEmpty);
  });

  testWidgets('非法地址不保存，且保留原有配置', (tester) async {
    await tester.pumpWidget(_wrap(const TurnServerEditor()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'not-a-turn-url');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    final saved = await SettingsService().getTurnServers();
    expect(saved, isEmpty);
  });

  testWidgets('删除一行动态移除对应输入框', (tester) async {
    await tester.pumpWidget(_wrap(const TurnServerEditor()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(6));

    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(3));
  });
}
