import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../theme/app_colors.dart';
import '../app_navigator.dart';

/// 全局轻提示时长：1.5 秒。
///
/// Flutter SnackBar 默认 4 秒，聊天类操作反馈（已复制/已保存之类）偏长，
/// 微信风格的 toast 约 1.5 秒。所有 toast 统一用这个时长。
const kAppSnackBarDuration = Duration(milliseconds: 1500);

/// Toast 语气：决定图标与颜色。
enum AppToastType { info, success, error }

/// 显示一条应用内 Toast（底部居中浮动卡片，带图标，可点击提前关闭）。
///
/// 桌面/移动统一使用自绘 Overlay，不占用 Scaffold 的 SnackBar 队列：
/// - 多条会竖着叠起来，不会互相顶掉；
/// - 有淡入 + 上滑动画，成功/失败用绿色勾/红色感叹号区分；
/// - 1.5 秒后自动消失，点一下可立即关闭。
void showAppToast(
  String message, {
  AppToastType type = AppToastType.info,
  Duration duration = kAppSnackBarDuration,
}) {
  final overlay = navigatorKey.currentState?.overlay;
  if (overlay != null) {
    _show(overlay, message, type, duration);
  }
}

/// 显示统一时长的轻提示（兼容旧调用点，内部走 [showAppToast]）。
///
/// 注意：跨 async gap 使用请先确认 context.mounted，或改用
/// [showAppSnackBarWithMessenger] 传入事先取好的 messenger。
void showAppSnackBar(
  BuildContext context,
  String message, {
  AppToastType type = AppToastType.info,
}) {
  final overlay = navigatorKey.currentState?.overlay ??
      (context.mounted ? Overlay.maybeOf(context) : null);
  if (overlay != null) {
    _show(overlay, message, type, kAppSnackBarDuration);
    return;
  }
  // 极端兜底（独立子窗口等没有全局 key 的场景）：保持旧的 SnackBar 行为
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message), duration: kAppSnackBarDuration),
    );
  }
}

/// [showAppSnackBar] 的 messenger 版本：await 之后使用，避免跨 async gap 用 context。
void showAppSnackBarWithMessenger(
  ScaffoldMessengerState messenger,
  String message, {
  AppToastType type = AppToastType.info,
}) {
  final overlay = navigatorKey.currentState?.overlay ??
      (messenger.mounted ? Overlay.maybeOf(messenger.context) : null);
  if (overlay != null) {
    _show(overlay, message, type, kAppSnackBarDuration);
    return;
  }
  messenger.showSnackBar(
    SnackBar(content: Text(message), duration: kAppSnackBarDuration),
  );
}

// ---------------------------------------------------------------------------
// Overlay Toast 实现
// ---------------------------------------------------------------------------

class _ToastData {
  const _ToastData({
    required this.id,
    required this.message,
    required this.type,
    required this.duration,
  });

  final int id;
  final String message;
  final AppToastType type;
  final Duration duration;
}

/// 当前挂着的 Toast（列表顺序 = 从上到下，新出现的在下面）
final List<_ToastData> _toasts = [];
OverlayEntry? _toastOverlay;
OverlayState? _toastOverlayState;
int _nextToastId = 0;

void _show(
  OverlayState overlay,
  String message,
  AppToastType type,
  Duration duration,
) {
  if (message.isEmpty) return;
  // 导航器被重建（子窗口/热重启/测试切换）时，先把挂在旧 Overlay 上的
  // Toast 清掉，避免往已销毁的 Overlay 里 markNeedsBuild
  if (_toastOverlay != null && _toastOverlayState != overlay) {
    try {
      _toastOverlay!.remove();
      _toastOverlay!.dispose();
    } catch (_) {}
    _toastOverlay = null;
    _toasts.clear();
  }
  _toastOverlayState = overlay;
  _toasts.add(_ToastData(
    id: _nextToastId++,
    message: message,
    type: type,
    duration: duration,
  ));
  final entry = _toastOverlay;
  if (entry == null) {
    final created = OverlayEntry(builder: (_) => const _ToastStack());
    _toastOverlay = created;
    overlay.insert(created);
  } else {
    entry.markNeedsBuild();
  }
}

void _dismissToast(int id) {
  _toasts.removeWhere((t) => t.id == id);
  final entry = _toastOverlay;
  if (entry == null) return;
  if (_toasts.isEmpty) {
    entry.remove();
    entry.dispose();
    _toastOverlay = null;
    _toastOverlayState = null;
  } else {
    entry.markNeedsBuild();
  }
}

/// 所有 Toast 装在一个 Overlay 里竖着叠（多条同时出现时不会互相压住）。
class _ToastStack extends StatelessWidget {
  const _ToastStack();

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      // 键盘弹起时整体上移，避免被挡住
      bottom: 48 + MediaQuery.viewInsetsOf(context).bottom,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final data in _toasts)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _ToastItem(key: ValueKey(data.id), data: data),
            ),
        ],
      ),
    );
  }
}

class _ToastItem extends StatefulWidget {
  const _ToastItem({super.key, required this.data});

  final _ToastData data;

  @override
  State<_ToastItem> createState() => _ToastItemState();
}

class _ToastItemState extends State<_ToastItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    reverseDuration: const Duration(milliseconds: 160),
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<Offset> _slide =
      Tween<Offset>(begin: const Offset(0, 0.25), end: Offset.zero)
          .animate(_curve);
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _controller.forward();
    _timer = Timer(widget.data.duration, _dismiss);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// 淡出之后再摘掉，别在动画途中把自己从 Overlay 里拔出来
  Future<void> _dismiss() async {
    _timer?.cancel();
    if (!mounted) return;
    await _controller.reverse();
    if (mounted) {
      _dismissToast(widget.data.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final colors = context.colors;
    final (IconData icon, Color iconColor) = switch (data.type) {
      AppToastType.success => (Icons.check_circle, colors.success),
      AppToastType.error => (Icons.error, colors.danger),
      AppToastType.info => (Icons.info, colors.accent),
    };

    return FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: _slide,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            // 长文案悬停可看全文
            child: Tooltip(
              message: data.message,
              waitDuration: const Duration(milliseconds: 600),
              child: GestureDetector(
                onTap: _dismiss,
                // Overlay 里没有 Scaffold，包 Material 才能拿到主题字体/水波
                child: Material(
                  type: MaterialType.transparency,
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 24),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 11),
                    decoration: BoxDecoration(
                      color: colors.popupBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.hairline, width: 0.5),
                      boxShadow: [
                        BoxShadow(
                          color: colors.shadow,
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(icon, size: 18, color: iconColor),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            data.message,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.35,
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 设置分组的描述文本：内容里的 http(s) 链接渲染成超链接（主题色+下划线），
/// 点击用系统浏览器打开（如语音转文字的服务获取地址）。
class LinkifiedDescriptionText extends StatefulWidget {
  final String text;
  final TextStyle? style;

  const LinkifiedDescriptionText(this.text, {super.key, this.style});

  @override
  State<LinkifiedDescriptionText> createState() =>
      _LinkifiedDescriptionTextState();
}

class _LinkifiedDescriptionTextState extends State<LinkifiedDescriptionText> {
  static final _urlPattern = RegExp(r'https?://[^\s，。；、）)]+');

  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();

    final linkStyle = (widget.style ?? const TextStyle()).copyWith(
      color: Theme.of(context).colorScheme.primary,
      decoration: TextDecoration.underline,
    );
    final spans = <InlineSpan>[];
    var rest = widget.text;
    while (true) {
      final match = _urlPattern.firstMatch(rest);
      if (match == null) {
        spans.add(TextSpan(text: rest, style: widget.style));
        break;
      }
      if (match.start > 0) {
        spans.add(TextSpan(text: rest.substring(0, match.start), style: widget.style));
      }
      final url = match.group(0)!;
      final recognizer = TapGestureRecognizer()
        ..onTap = () => launchUrl(Uri.parse(url),
            mode: LaunchMode.externalApplication);
      _recognizers.add(recognizer);
      spans.add(TextSpan(text: url, style: linkStyle, recognizer: recognizer));
      rest = rest.substring(match.end);
    }
    return Text.rich(TextSpan(children: spans));
  }
}
