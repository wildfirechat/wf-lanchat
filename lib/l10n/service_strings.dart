import 'dart:io';

import '../utils/conversation_preview.dart';
import 'app_strings.dart';

/// 服务层（无 BuildContext）的文案入口。
///
/// 服务层拿不到 context，无法走 `context.tr()`；统一改用 [trService]：
/// 语言跟随应用内设置（UI 层在语言变化时写入 [serviceLocaleTag]），
/// 未设置（跟随系统）时按系统 locale（`Platform.localeName`）解析。
///
/// 用法与 tr 一致：`trService('key')`、`trService('key', {'name': x})`。

/// 当前服务层语言 tag；null = 跟随系统。由 main.dart 在语言设置变化时同步。
String? serviceLocaleTag;

/// 取服务层文案（带可选占位替换）
String trService(String key, [Map<String, String>? params]) {
  final tag = serviceLocaleTag ?? _systemLocaleTag();
  var result = lookupString(tag, key);
  if (params != null) {
    params.forEach((k, v) => result = result.replaceAll('{$k}', v));
  }
  return result;
}

String _systemLocaleTag() {
  try {
    return languageTagForLocaleName(Platform.localeName);
  } catch (_) {
    return 'zh';
  }
}

/// 把会话摘要标记（见 utils/conversation_preview.dart）解析为当前服务语言
/// 文案。仅用于系统通知等瞬态场景；持久化（DB 摘要）必须存标记本身。
String trServicePreview(String preview) => resolvePreview(
      preview,
      t: (key) => trService(key),
      tp: (key, params) => trService(key, params),
    );
