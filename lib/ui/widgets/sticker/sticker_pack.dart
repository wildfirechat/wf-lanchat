import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:flutter/services.dart';

/// 内置动态表情包（Noto Emoji，Telegram .tgs = gzip 压缩的 Lottie）。
///
/// 资源目录 `assets/sticker/noto_emoji/`，`pack.json` 描述标题、封面与顺序；
/// 目前已复制到本项目，后续新增贴纸包只需按同样目录结构放入并在此登记。
class StickerPack {
  const StickerPack({
    required this.titles,
    required this.coverPath,
    required this.stickerPaths,
  });

  /// 语言代码 → 名称（pack.json 的 title 字段）
  final Map<String, String> titles;
  final String coverPath;
  final List<String> stickerPaths;

  String titleFor(Locale locale) =>
      titles[locale.languageCode] ?? titles['zh'] ?? titles['en'] ?? 'Stickers';

  static const String _root = 'assets/sticker/noto_emoji/';
  static StickerPack? _loaded;
  static Future<StickerPack>? _loading;

  /// 已加载的包；未加载完成时为 null。
  static StickerPack? get loaded => _loaded;

  static Future<StickerPack> load() {
    return _loading ??= _load();
  }

  static Future<StickerPack> _load() async {
    final raw = await rootBundle.loadString('${_root}pack.json');
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final stickers = (map['stickers'] as List?)?.cast<String>() ?? const <String>[];
    final cover = (map['cover'] as String?) ??
        (stickers.isNotEmpty ? stickers.first : '');
    final pack = StickerPack(
      titles: (map['title'] as Map?)
              ?.map((key, value) => MapEntry('$key', '$value')) ??
          const {},
      coverPath: '$_root$cover',
      stickerPaths: [for (final name in stickers) '$_root$name'],
    );
    _loaded = pack;
    return pack;
  }
}
