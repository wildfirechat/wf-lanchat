import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Linux 下 Flutter 的默认字体（GTK 字体 / Roboto）遇到中文字形时不一定能回退到
/// 系统中的中文字体，麒麟、统信等国产系统上会看到整屏“方块”（tofu）。
///
/// 这里做两件事：
/// 1. 运行时把随包附带的中文字体（[linux/packaging/fonts] 里的思源黑体）注册成
///    一个字体族，Linux 打包脚本会把它放进 `<安装目录>/data/fonts/`；
/// 2. 给全局主题一条显式的 CJK 回退链（系统里常见的中文字体名），
///    即使没附带字体也能命中系统自带的中文字体。
const String kCjkFontFamily = 'WFLanChatCJK';

/// CJK 回退链：优先用随包字体，其次按国产系统常见的字体名兜底。
const List<String> kCjkFontFallback = <String>[
  kCjkFontFamily,
  'Noto Sans CJK SC',
  'Source Han Sans SC',
  'Source Han Sans CN',
  'WenQuanYi Micro Hei',
  'WenQuanYi Zen Hei',
  'Droid Sans Fallback',
  'Noto Sans SC',
  'Microsoft YaHei',
  'PingFang SC',
];

bool _cjkFontLoaded = false;

/// 是否已经把随包中文字体注册进引擎。
bool get cjkFontLoaded => _cjkFontLoaded;

/// 在 Linux / 统信 / 麒麟等环境注册随包附带的中文字体。
///
/// 找不到字体文件时静默跳过（主题里的 [kCjkFontFallback] 仍然会命中系统字体）。
Future<void> loadBundledCjkFont() async {
  if (!(Platform.isLinux || Platform.isWindows)) return;
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final candidates = <String>[
    // 打包后的位置：/opt/apps/<appid>/files/data/fonts/
    '$exeDir/data/fonts/NotoSansCJKsc-Regular.otf',
    // 开发期直接吃源码目录
    '$exeDir/data/flutter_assets/assets/fonts/NotoSansCJKsc-Regular.otf',
  ];
  for (final path in candidates) {
    final file = File(path);
    if (!await file.exists()) continue;
    try {
      final bytes = await file.readAsBytes();
      final loader = FontLoader(kCjkFontFamily)
        ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
      _cjkFontLoaded = true;
      debugPrint('[font] 已加载中文字体：$path');
      return;
    } catch (e) {
      debugPrint('[font] 加载中文字体失败（$path）：$e');
    }
  }
  debugPrint('[font] 未找到随包中文字体，改用系统中文字体回退链');
}
