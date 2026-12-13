import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/theme/app_colors.dart';
import 'package:wflanchat/theme/app_theme.dart';
import 'package:wflanchat/ui/app_navigator.dart';
import 'package:wflanchat/ui/widgets/app_toast.dart';

Widget _app() => MaterialApp(
      navigatorKey: navigatorKey,
      theme: buildAppTheme(AppColors.light, Brightness.light),
      home: const Scaffold(body: SizedBox.expand()),
    );

void main() {
  testWidgets('成功 toast：绿色勾选图标，到时自动消失', (tester) async {
    await tester.pumpWidget(_app());
    showAppToast(
      '保存成功',
      type: AppToastType.success,
      duration: const Duration(seconds: 1),
    );

    await tester.pump(); // 插入 Overlay
    await tester.pump(const Duration(milliseconds: 250)); // 入场动画
    expect(find.text('保存成功'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);

    await tester.pump(const Duration(seconds: 1)); // 计时器触发
    await tester.pump(const Duration(milliseconds: 300)); // 淡出完成
    await tester.pump(); // Overlay 移除后的重建
    expect(find.text('保存成功'), findsNothing);
  });

  testWidgets('失败 toast：红色错误图标，点击可提前关闭', (tester) async {
    await tester.pumpWidget(_app());
    showAppToast(
      '保存失败',
      type: AppToastType.error,
      duration: const Duration(seconds: 5),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('保存失败'), findsOneWidget);
    expect(find.byIcon(Icons.error), findsOneWidget);

    await tester.tap(find.byIcon(Icons.error));
    await tester.pumpAndSettle();
    expect(find.text('保存失败'), findsNothing);
  });

  testWidgets('多条 toast 竖着叠起来，互不顶掉', (tester) async {
    await tester.pumpWidget(_app());
    showAppToast('第一条',
        type: AppToastType.info, duration: const Duration(seconds: 1));
    showAppToast('第二条',
        type: AppToastType.success, duration: const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('第一条'), findsOneWidget);
    expect(find.text('第二条'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('第一条'), findsNothing);
    expect(find.text('第二条'), findsNothing);
  });

  testWidgets('showAppSnackBar 也走自绘 toast', (tester) async {
    await tester.pumpWidget(_app());
    showAppSnackBar(
      tester.element(find.byType(Scaffold)),
      '已复制',
      type: AppToastType.success,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('已复制'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);

    // 等自动消失，避免测试结束时还有挂起的 Timer
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('已复制'), findsNothing);
  });
}
