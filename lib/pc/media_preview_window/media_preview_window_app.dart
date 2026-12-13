import 'dart:async';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../l10n/service_strings.dart';
import '../../services/settings_service.dart';
import '../../ui/widgets/image_viewer_page.dart';
import '../multi_window/window_event_channel.dart';

/// 图片预览子窗口 App（desktop_multi_window 子引擎入口，见 main.dart 分发）。
///
/// 暗色背景多图预览：PageView 翻页 + ←/→ 键 + ESC 关闭；
/// 主窗口换图时经 'mediaPreview.show' 事件更新内容（窗口复用）。
class MediaPreviewWindowApp extends StatefulWidget {
  final int windowId;
  final Map<String, dynamic> arguments;

  const MediaPreviewWindowApp({
    super.key,
    required this.windowId,
    required this.arguments,
  });

  @override
  State<MediaPreviewWindowApp> createState() => _MediaPreviewWindowAppState();
}

class _MediaPreviewWindowAppState extends State<MediaPreviewWindowApp>
    with WindowListener {
  List<String> _paths = const [];
  int _index = 0;
  PageController? _pageController;
  final _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _applyArgs(widget.arguments);

    // 主窗口复用窗口换图
    WindowEventChannel().register('mediaPreview.show', (args) async {
      if (args is Map && mounted) {
        setState(() => _applyArgs(args));
      }
      return null;
    });
    WindowEventChannel().listen();

    // 首帧后初始化 window_manager 并通知主窗口 ready
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 子窗口是独立 isolate：从设置读语言，让 trService 跟随应用内语言设置
      final localeMode = await SettingsService().getLocaleMode();
      serviceLocaleTag = localeMode == 'follow_system' ? null : localeMode;
      await windowManager.ensureInitialized();
      await windowManager.setTitle(trService('imagePreviewTitle'));
      windowManager.addListener(this);
      await WindowEventChannel.invoke(
          0, 'mediaPreview.ready', {'windowId': widget.windowId});
    });
  }

  void _applyArgs(Map<dynamic, dynamic> args) {
    _paths = [
      for (final p in (args['paths'] as List? ?? const [])) p.toString(),
    ];
    final index = args['index'] as int? ?? 0;
    _index = _paths.isEmpty ? 0 : index.clamp(0, _paths.length - 1);
    _pageController?.dispose();
    _pageController = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _pageController?.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// 系统关闭按钮：通知主窗口清状态（Linux 收不到本事件，
  /// 主窗口靠 ensureWindowAlive 兜底），窗口由系统照常关闭
  @override
  Future<void> onWindowClose() async {
    await WindowEventChannel.invoke(
        0, 'mediaPreview.windowClosed', {'windowId': widget.windowId});
  }

  Future<void> _closeWindow() async {
    await WindowEventChannel.invoke(
        0, 'mediaPreview.windowClosed', {'windowId': widget.windowId});
    await WindowController.fromWindowId(widget.windowId).close();
  }

  void _turnPage(int delta) {
    if (_paths.isEmpty) return;
    final next = (_index + delta).clamp(0, _paths.length - 1);
    if (next == _index) return;
    _pageController?.animateToPage(
      next,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      unawaited(_closeWindow());
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _turnPage(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _turnPage(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focusNode,
          autofocus: true,
          onKeyEvent: _onKeyEvent,
          child: Stack(
            children: [
              if (_paths.isNotEmpty)
                PageView.builder(
                  controller: _pageController,
                  itemCount: _paths.length,
                  onPageChanged: (i) => setState(() => _index = i),
                  itemBuilder: (context, i) => ZoomableImageView(
                    key: ValueKey(_paths[i]),
                    imagePath: _paths[i],
                  ),
                ),
              // 多图时的左右翻页按钮
              if (_paths.length > 1) ...[
                if (_index > 0)
                  Positioned(
                    left: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _NavButton(
                        icon: Icons.chevron_left,
                        onTap: () => _turnPage(-1),
                      ),
                    ),
                  ),
                if (_index < _paths.length - 1)
                  Positioned(
                    right: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _NavButton(
                        icon: Icons.chevron_right,
                        onTap: () => _turnPage(1),
                      ),
                    ),
                  ),
                Positioned(
                  bottom: 12,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Text(
                      '${_index + 1} / ${_paths.length}',
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white54),
                    ),
                  ),
                ),
              ],
              Positioned(
                top: 8,
                right: 8,
                child: _NavButton(icon: Icons.close, onTap: _closeWindow),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 预览窗上的半透明圆形按钮（翻页/关闭）
class _NavButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _NavButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white24,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 36,
          height: 36,
          child: Icon(icon, color: Colors.white, size: 20),
        ),
      ),
    );
  }
}
