import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../theme/app_colors.dart';

/// Windows 主窗口的自绘标题栏（参考 flutter-chat 的 PcWindowCaption）。
/// 系统标题栏已在 main() 中设为 TitleBarStyle.hidden，由本控件接管：
/// 整条可拖动、双击切换最大化，右侧为最小化/最大化/关闭按钮。
/// 关闭走 windowManager.close()，由 TrayService 的拦截逻辑隐藏到托盘。
///
/// 仅 Windows 使用；macOS 是原生自绘交通灯，Linux 保持系统标题栏。
class WindowsCaption extends StatefulWidget {
  const WindowsCaption({super.key});

  static const double height = 32;

  @override
  State<WindowsCaption> createState() => _WindowsCaptionState();
}

class _WindowsCaptionState extends State<WindowsCaption> with WindowListener {
  bool _isMaximized = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.isMaximized().then((value) {
      if (mounted && value != _isMaximized) {
        setState(() => _isMaximized = value);
      }
    });
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() {
    if (mounted) setState(() => _isMaximized = true);
  }

  @override
  void onWindowUnmaximize() {
    if (mounted) setState(() => _isMaximized = false);
  }

  void _toggleMaximize() {
    if (_isMaximized) {
      windowManager.unmaximize();
    } else {
      windowManager.maximize();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      height: WindowsCaption.height,
      color: colors.sidebarBgDesktop,
      child: Row(
        children: [
          // 拖动区：占满按钮以外的全部宽度，双击切换最大化
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => windowManager.startDragging(),
              onDoubleTap: _toggleMaximize,
            ),
          ),
          _CaptionButton(
            icon: Icons.remove,
            onPressed: () => windowManager.minimize(),
          ),
          _CaptionButton(
            icon: _isMaximized ? Icons.filter_none : Icons.crop_square,
            iconSize: 14,
            onPressed: _toggleMaximize,
          ),
          _CaptionButton(
            icon: Icons.close,
            hoverColor: const Color(0xFFE81123),
            hoverIconColor: Colors.white,
            onPressed: () => windowManager.close(),
          ),
        ],
      ),
    );
  }
}

class _CaptionButton extends StatefulWidget {
  final IconData icon;
  final double iconSize;
  final VoidCallback onPressed;
  final Color? hoverColor;
  final Color? hoverIconColor;

  const _CaptionButton({
    required this.icon,
    required this.onPressed,
    this.iconSize = 16,
    this.hoverColor,
    this.hoverIconColor,
  });

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: Container(
          width: 46,
          height: WindowsCaption.height,
          color: _hovered
              ? (widget.hoverColor ?? colors.hoverOverlay)
              : Colors.transparent,
          child: Icon(
            widget.icon,
            size: widget.iconSize,
            color: _hovered
                ? (widget.hoverIconColor ?? colors.iconPrimary)
                : colors.iconSecondary,
          ),
        ),
      ),
    );
  }
}
