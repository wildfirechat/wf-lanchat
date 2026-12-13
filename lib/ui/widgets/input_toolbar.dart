import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';

/// 输入框工具条尺寸（对齐 wf-enterprise-chat）：32×32 点击区、20 号图标。
const double kInputToolbarButtonSize = 32;
const double kInputToolbarIconSize = 20;

/// 输入框工具条按钮：
/// - 32×32 点击区、4px 圆角；
/// - 悬停时浅灰底 + 图标由 secondary 加深到 primary；
/// - 固定色按钮（如发送）通过 [color] 指定，不参与悬停变色。
class InputToolbarButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 固定图标色；null 时按悬停态在 iconSecondary / iconPrimary 间切换
  final Color? color;

  const InputToolbarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
  });

  @override
  State<InputToolbarButton> createState() => _InputToolbarButtonState();
}

class _InputToolbarButtonState extends State<InputToolbarButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final iconColor =
        widget.color ?? (_hovered ? colors.iconPrimary : colors.iconSecondary);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: InkWell(
          onTap: widget.onPressed,
          borderRadius: BorderRadius.circular(4),
          child: Container(
            width: kInputToolbarButtonSize,
            height: kInputToolbarButtonSize,
            decoration: BoxDecoration(
              color: _hovered ? colors.hoverOverlay : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Icon(
              widget.icon,
              size: kInputToolbarIconSize,
              color: iconColor,
            ),
          ),
        ),
      ),
    );
  }
}
