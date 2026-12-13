import 'dart:io';

import 'package:flutter/material.dart';
import '../../l10n/app_strings.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_icons.dart';
import 'input_toolbar.dart';

/// 截图按钮组（对齐微信 PC / flutter-chat）：剪刀按钮 = 普通截图（窗口可入镜），
/// 紧贴的窄下拉箭头弹出菜单，含"截图"与"隐藏窗口截图"（排除本 App 窗口）。
///
/// 三个桌面平台都显示下拉箭头：
/// - macOS：ScreenCaptureKit 原生支持排除自身窗口；
/// - Windows/Linux：flameshot 截图前隐藏/保持本 App 窗口。
class ScreenshotToolButton extends StatelessWidget {
  /// 触发截图；hideWindow=true 表示隐藏窗口截图
  final void Function({bool hideWindow}) onCapture;

  const ScreenshotToolButton({super.key, required this.onCapture});

  @override
  Widget build(BuildContext context) {
    final isDesktop =
        Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        InputToolbarButton(
          icon: AppIcons.screenshot,
          tooltip: context.tr('screenshot'),
          onPressed: () => onCapture(),
        ),
        if (isDesktop) _MenuArrow(onCapture: onCapture),
      ],
    );
  }
}

/// 截图按钮右侧紧贴的窄下拉箭头（宽 16，弹出截图方式菜单）
class _MenuArrow extends StatefulWidget {
  final void Function({bool hideWindow}) onCapture;

  const _MenuArrow({required this.onCapture});

  @override
  State<_MenuArrow> createState() => _MenuArrowState();
}

class _MenuArrowState extends State<_MenuArrow> {
  bool _hovered = false;

  void _showMenu(BuildContext context, Offset globalPosition) {
    final overlayBox = Overlay.of(context).context.findRenderObject() as RenderBox;
    final localPosition = overlayBox.globalToLocal(globalPosition);
    showMenu<bool>(
      context: context,
      position: RelativeRect.fromLTRB(
        localPosition.dx,
        localPosition.dy,
        localPosition.dx,
        localPosition.dy,
      ),
      items: [
        _hoverMenuItem(value: false, label: context.tr('screenshot')),
        _hoverMenuItem(value: true, label: context.tr('hideWindowCapture')),
      ],
    ).then((value) {
      if (value != null) {
        widget.onCapture(hideWindow: value);
      }
    });
  }

  /// 菜单条目：hover 背景为"会话选中"绿底（该 Flutter 版本的
  /// PopupMenuThemeData 没有 hoverColor，自绘实现）
  PopupMenuItem<bool> _hoverMenuItem({
    required bool value,
    required String label,
  }) {
    return PopupMenuItem<bool>(
      value: value,
      height: 34,
      padding: EdgeInsets.zero,
      child: _HoverHighlight(label: label),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (details) => _showMenu(context, details.globalPosition),
        child: Container(
          width: 16,
          height: kInputToolbarButtonSize,
          decoration: BoxDecoration(
            color: _hovered ? context.colors.hoverOverlay : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Icon(
            AppIcons.chevronDown,
            size: 14,
            color: _hovered
                ? context.colors.iconPrimary
                : context.colors.iconSecondary,
          ),
        ),
      ),
    );
  }
}

/// 自绘 hover 高亮的菜单条目内容
class _HoverHighlight extends StatefulWidget {
  final String label;

  const _HoverHighlight({required this.label});

  @override
  State<_HoverHighlight> createState() => _HoverHighlightState();
}

class _HoverHighlightState extends State<_HoverHighlight> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        width: double.infinity,
        // 不能用 double.infinity：菜单 IntrinsicWidth 测量时高度无界会
        // 直接崩布局（BoxConstraints forces an infinite height），
        // 与 PopupMenuItem 的 height: 34 对齐即可填满整行
        height: 34,
        color: _hovered ? context.colors.cellSelectedDesktop : null,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.centerLeft,
        child: Text(
          widget.label,
          style: TextStyle(
            color: _hovered ? context.colors.onAccent : null,
          ),
        ),
      ),
    );
  }
}
