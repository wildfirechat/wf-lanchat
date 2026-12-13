import 'package:flutter/material.dart';

/// TextField/TextFormField 的 hint 默认是一个可命中的 RenderParagraph，
/// 会盖在输入区上方：点到提示文字的笔画时，点击被它吃掉，输入框不聚焦。
/// 设置页的"服务地址"提示很长，表现为输入框有些区域点不了。
///
/// 用 IgnorePointer 包一层后点击可以穿透到输入框；[InputDecoration.hint]
/// 是 Widget，不会像 hintText 那样自动套用 hintStyle，所以这里显式给样式。
Widget appHint(
  BuildContext context,
  String text, {
  double? fontSize,
}) {
  final theme = Theme.of(context);
  return IgnorePointer(
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyLarge?.copyWith(
        fontSize: fontSize,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    ),
  );
}
