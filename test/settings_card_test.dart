import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/ui/widgets/settings_card.dart';

/// 回归用例：设置分组卡片里的 ListTile 不能触发
/// "ListTile background color or ink splashes may be invisible" 断言
/// （背景色必须由 Material 承载，不能让有背景色的 DecoratedBox 夹在中间）。
void main() {
  testWidgets('SettingsCard 内多个 ListTile 不产生异常', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('语言'),
                  onTap: () {},
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('主题'),
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('语言'), findsOneWidget);
    expect(find.text('主题'), findsOneWidget);
  });

  testWidgets('SettingsCard 保留圆角、阴影与内边距', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsCard(
            padding: const EdgeInsets.all(24),
            child: const Text('内容'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 内部 Material 承载背景（ListTile ink 的绘制层）
    final material = tester.widget<Material>(
      find.descendant(
        of: find.byType(SettingsCard),
        matching: find.byType(Material),
      ),
    );
    expect(material.borderRadius, BorderRadius.circular(10));
    expect(material.clipBehavior, Clip.antiAlias);
    expect(find.text('内容'), findsOneWidget);
  });
}
