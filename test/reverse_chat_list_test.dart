import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 与 ChatPanel/GroupChatPanel 相同的列表形态：reverse + 倒序取 items。
/// [newestFirst] 下标 0 = 最新消息（显示在底部），末尾 = 更早的历史。
class _ListHarness extends StatelessWidget {
  final ScrollController controller;
  final ValueNotifier<List<String>> newestFirst;

  const _ListHarness({required this.controller, required this.newestFirst});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 200,
          height: 400,
          child: ValueListenableBuilder<List<String>>(
            valueListenable: newestFirst,
            builder: (context, items, _) => ListView.builder(
              controller: controller,
              reverse: true,
              itemCount: items.length,
              itemBuilder: (context, index) =>
                  SizedBox(height: 100, child: Text(items[index])),
            ),
          ),
        ),
      ),
    );
  }
}

void main() {
  group('reverse 聊天列表滚动稳定性', () {
    testWidgets('顶部追加更早历史：当前视口完全不动（不再整页跳动）',
        (tester) async {
      final controller = ScrollController();
      final items = ValueNotifier<List<String>>(
        List.generate(20, (i) => 'n$i'), // n0 最新，n19 最旧
      );
      addTearDown(items.dispose);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _ListHarness(controller: controller, newestFirst: items),
      );
      // 往上翻到历史位置
      controller.jumpTo(500);
      await tester.pumpAndSettle();
      expect(controller.offset, 500);
      final before = tester.getTopLeft(find.text('n8'));

      // 模拟 loadMore：更早的消息追加在 items 末尾（列表另一端）
      items.value = [...items.value, 'n20', 'n21', 'n22'];
      await tester.pumpAndSettle();

      // 关键：偏移不变，之前正在看的内容位置也不变
      expect(controller.offset, 500);
      expect(tester.getTopLeft(find.text('n8')), before);
    });

    testWidgets('在底部时插入新消息：视口保持贴底且新消息可见', (tester) async {
      final controller = ScrollController();
      final items = ValueNotifier<List<String>>(
        List.generate(20, (i) => 'n$i'),
      );
      addTearDown(items.dispose);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _ListHarness(controller: controller, newestFirst: items),
      );
      await tester.pumpAndSettle();
      expect(controller.offset, 0);

      // 新消息插入 items 开头（底部）
      items.value = ['new', ...items.value];
      await tester.pumpAndSettle();

      // reverse 列表贴底时 offset 仍是 0，最新消息在底部可见
      expect(controller.offset, 0);
      expect(find.text('new'), findsOneWidget);
    });
  });
}
