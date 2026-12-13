import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/ui/widgets/conversation_send_state_badge.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('failed 状态：红色感叹号 + 失败提示', (tester) async {
    await tester.pumpWidget(_wrap(
      const ConversationSendStateBadge(state: ConversationSendStateBadge.failed),
    ));
    await tester.pumpAndSettle();

    final iconFinder = find.byIcon(Icons.error_outline);
    expect(iconFinder, findsOneWidget);
    final icon = tester.widget<Icon>(iconFinder);
    expect(icon.color, Colors.red);
    expect(icon.size, 14);
    expect(find.byTooltip('Some messages failed to send'), findsOneWidget);
  });

  testWidgets('pending 状态：橙色时钟 + 等待发送提示', (tester) async {
    await tester.pumpWidget(_wrap(
      const ConversationSendStateBadge(state: ConversationSendStateBadge.pending),
    ));
    await tester.pumpAndSettle();

    final iconFinder = find.byIcon(Icons.schedule);
    expect(iconFinder, findsOneWidget);
    expect(tester.widget<Icon>(iconFinder).color, Colors.orange);
    expect(
      find.byTooltip(
          'Some messages are waiting to be sent (peer offline, will retry automatically)'),
      findsOneWidget,
    );
  });

  testWidgets('支持自定义尺寸', (tester) async {
    await tester.pumpWidget(_wrap(
      const ConversationSendStateBadge(
        state: ConversationSendStateBadge.failed,
        size: 18,
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.widget<Icon>(find.byIcon(Icons.error_outline)).size, 18);
  });
}
