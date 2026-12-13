import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/widgets.dart';

/// 输入框工具条图标，统一取自 Fluent UI System Icons（Teams 同款），
/// 对齐 wf-enterprise-chat：20 号线性图标，不再混用 Material 实心/描边。
///
/// 调用点只引用语义名，换图标库只改这一个文件。
class AppIcons {
  AppIcons._();

  // ---- 输入框工具条（20 号线性） ----
  static const IconData emoji = FluentIcons.emoji_20_regular;
  static const IconData keyboard = FluentIcons.keyboard_20_regular;
  static const IconData image = FluentIcons.image_20_regular;
  static const IconData attach = FluentIcons.attach_20_regular;
  static const IconData folder = FluentIcons.folder_20_regular;
  static const IconData screenshot = FluentIcons.cut_20_regular;
  static const IconData camera = FluentIcons.camera_20_regular;
  static const IconData mic = FluentIcons.mic_20_regular;
  static const IconData stop = FluentIcons.stop_20_filled;
  static const IconData send = FluentIcons.send_20_filled;
  static const IconData close = FluentIcons.dismiss_20_regular;

  /// 工具条下拉箭头（显示尺寸 12~14）
  static const IconData chevronDown = FluentIcons.chevron_down_12_regular;
}
