import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';

/// 在 [anchorKey] 上方弹出表情面板（对齐 wf-enterprise-chat 的 PC 表情弹层）。
///
/// 返回关闭函数；点击弹层外部、选择表情/动态表情后都会自动关闭。
/// 调用方在 dispose 时也应调用一次关闭函数，避免 OverlayEntry 泄漏。
VoidCallback showEmojiPopover({
  required BuildContext context,
  required GlobalKey anchorKey,
  required Widget Function(VoidCallback close) builder,
  double width = 400,
  double height = 300,
  VoidCallback? onClosed,
}) {
  final overlay = Overlay.of(context);
  final overlayBox = overlay.context.findRenderObject() as RenderBox;
  final anchorBox =
      anchorKey.currentContext?.findRenderObject() as RenderBox?;
  final Rect anchor = anchorBox == null
      ? Rect.fromLTWH(
          overlayBox.size.width / 2,
          overlayBox.size.height - 80,
          0,
          0,
        )
      : anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox) &
          anchorBox.size;

  final cardWidth =
      width.clamp(240.0, overlayBox.size.width - 16).toDouble();
  final left = (anchor.center.dx - cardWidth / 2)
      .clamp(8.0, overlayBox.size.width - cardWidth - 8)
      .toDouble();
  final bottom = overlayBox.size.height - anchor.top + 8;

  late final OverlayEntry entry;
  var closed = false;
  void close() {
    if (closed) return;
    closed = true;
    entry.remove();
    entry.dispose();
    onClosed?.call();
  }

  entry = OverlayEntry(
    builder: (overlayContext) {
      final colors = overlayContext.colors;
      return Stack(
        children: [
          // 点击弹层外部关闭；不拦截滚动/键盘事件，只处理点击
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: close,
              child: const SizedBox.expand(),
            ),
          ),
          Positioned(
            left: left,
            bottom: bottom,
            child: Material(
              color: Colors.transparent,
              child: Container(
                width: cardWidth,
                height: height,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.hairline),
                  boxShadow: [
                    BoxShadow(
                      color: colors.shadow,
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: builder(close),
              ),
            ),
          ),
        ],
      );
    },
  );
  overlay.insert(entry);
  return close;
}
