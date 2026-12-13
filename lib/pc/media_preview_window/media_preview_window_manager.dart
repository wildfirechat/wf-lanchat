import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/widgets.dart';

import '../../services/database.dart';
import '../multi_window/sub_window_manager_base.dart';
import '../multi_window/window_event_channel.dart';
import '../multi_window/window_kind.dart';

/// 会话消息图片点击（桌面端）：收集会话内全部图片路径，
/// 打开/复用预览窗并定位到被点的那张
Future<void> openConversationImagePreview(
  List<Message> messages,
  String tappedPath,
) {
  final paths = [
    for (final m in messages)
      if (m.type == 'image' && m.filePath != null) m.filePath!,
  ];
  final index = paths.indexOf(tappedPath);
  return MediaPreviewWindowManager.instance.show(
    paths: paths.isEmpty ? [tappedPath] : paths,
    index: index < 0 ? 0 : index,
  );
}

/// PC 主窗口侧图片预览窗管理器。
///
/// 复用策略 updateContent：窗口已开时发 'mediaPreview.show' 换内容并置顶，
/// 不重复开新窗口（对齐微信 PC 单预览窗行为）。
class MediaPreviewWindowManager extends SubWindowManagerBase {
  MediaPreviewWindowManager._();

  static final MediaPreviewWindowManager instance =
      MediaPreviewWindowManager._();

  List<String> _paths = const [];
  int _index = 0;

  /// 打开/复用预览窗展示 [paths] 中第 [index] 张
  Future<void> show({required List<String> paths, required int index}) async {
    if (paths.isEmpty) return;
    _paths = paths;
    _index = index.clamp(0, paths.length - 1);
    installHandlers();
    if (await reuseExistingWindow()) return;
    await createAndShow();
  }

  @override
  String get windowKind => 'mediaPreview';

  @override
  String get creationWindowKind => kMediaPreviewWindowKind;

  @override
  SubWindowReusePolicy get reusePolicy => SubWindowReusePolicy.updateContent;

  @override
  Map<String, dynamic> createPayload() => {'paths': _paths, 'index': _index};

  @override
  Size initialWindowSize() => const Size(960, 640);

  @override
  Future<void> onReuseContent(WindowController controller) async {
    await WindowEventChannel.invoke(
      controller.windowId,
      'mediaPreview.show',
      {'paths': _paths, 'index': _index},
    );
  }
}
