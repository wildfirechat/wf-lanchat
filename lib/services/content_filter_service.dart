import 'package:flutter/services.dart';

/// 不良内容敏感词过滤（App Store 1.2 UGC 合规）。
///
/// 词表来自 `assets/docs/blocked_words.txt`（一行一词，`#` 开头为注释行），
/// 首次使用时懒加载并缓存。命中词替换为等量 `*`：纯 ASCII 词按整词匹配
/// （避免 "ass" 误伤 "class" 这类单词），非 ASCII 词按子串匹配；
/// 大小写不敏感。只过滤接收到的消息，不过滤本机发出的消息。
class ContentFilterService {
  ContentFilterService._();

  static final ContentFilterService instance = ContentFilterService._();

  List<String>? _words;
  Future<void>? _loading;

  /// 确保词表已加载（并发安全；加载失败按空词表放行，不影响收发）
  Future<void> ensureLoaded() {
    final words = _words;
    if (words != null) return Future.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final raw = await rootBundle.loadString('assets/docs/blocked_words.txt');
      _words = raw
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty && !line.startsWith('#'))
          .toList();
    } catch (_) {
      _words = const [];
    }
  }

  static final _asciiPattern = RegExp(r'^[\x20-\x7E]+$');

  /// 过滤文本：命中词替换为等量 `*`。词表未加载时原样返回。
  String filterText(String text) {
    final words = _words;
    if (words == null || words.isEmpty || text.isEmpty) return text;
    var result = text;
    for (final word in words) {
      final pattern = _asciiPattern.hasMatch(word)
          ? r'\b' + RegExp.escape(word) + r'\b'
          : RegExp.escape(word);
      result = result.replaceAllMapped(
        RegExp(pattern, caseSensitive: false),
        (match) => '*' * match.group(0)!.length,
      );
    }
    return result;
  }

  /// 确保词表已加载后过滤（App Store 1.2 各处调用点的一步封装）。
  /// 词表加载失败时按空词表原样返回，不影响收发。
  Future<String> filterTextAsync(String? text) async {
    if (text == null || text.isEmpty) return text ?? '';
    await ensureLoaded();
    return filterText(text);
  }
}
