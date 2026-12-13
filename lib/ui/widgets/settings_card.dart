import 'package:flutter/material.dart';

/// 设置页的分组卡片：白色圆角卡片 + 轻阴影 + 内边距。
///
/// 背景色由内部的 [Material] 承载，而不是外层 Container 的 BoxDecoration：
/// Flutter 的 ListTile 会在"有背景色的 DecoratedBox 且中间没有 Material"时
/// 抛出断言（ListTile background color or ink splashes may be invisible），
/// 这样处理后卡片里的 ListTile 水波纹/背景色也能正常绘制。
class SettingsCard extends StatelessWidget {
  const SettingsCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(10);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 6,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}
