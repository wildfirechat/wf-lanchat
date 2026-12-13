import 'package:flutter/widgets.dart';

import 'strings_ar.dart';
import 'strings_de.dart';
import 'strings_en.dart';
import 'strings_es.dart';
import 'strings_fr.dart';
import 'strings_ja.dart';
import 'strings_ko.dart';
import 'strings_pt.dart';
import 'strings_ru.dart';
import 'strings_zh.dart';
import 'strings_zh_hant.dart';

/// 应用内文案（11 种语言）。
///
/// 手写 key → 各语言 map 方案（不用 gen-l10n/arb 代码生成）。
/// key 用英文小驼峰；每种语言一个 `strings_xx.dart` 文件（key → 译文）。
/// zh 为兜底语言：当前语言缺 key 时回退 zh，连 zh 都没有时返回 key 本身（便于排查遗漏）。
///
/// 调用点统一用 [Tr] 扩展：`context.tr('settings')`；
/// 含变量的动态文案在译文里写 `{name}` 占位，用 `context.trp(key, {...})`。
class S {
  S(this.locale);

  final Locale locale;

  static S of(BuildContext context) => S(Localizations.localeOf(context));

  /// 当前语言 tag（如 'zh'、'zh-Hant'、'en'），未支持的语言回退 'zh'
  String get lang => languageTagForLocale(locale);

  String t(String key) =>
      _stringsByLang[lang]?[key] ?? stringsZh[key] ?? key;

  /// 带占位替换的翻译：`{name}` 形式的占位会被 params 逐个替换
  String tp(String key, Map<String, String> params) {
    var result = t(key);
    params.forEach((k, v) => result = result.replaceAll('{$k}', v));
    return result;
  }

  static const Map<String, Map<String, String>> _stringsByLang = {
    'zh': stringsZh,
    'zh-Hant': stringsZhHant,
    'en': stringsEn,
    'ja': stringsJa,
    'ko': stringsKo,
    'fr': stringsFr,
    'de': stringsDe,
    'es': stringsEs,
    'ar': stringsAr,
    'pt': stringsPt,
    'ru': stringsRu,
  };
}

/// 一种界面语言。[tag] 用于设置项存储（SharedPreferences）与语言解析；
/// [nativeName] 在语言选择列表中原样展示（语言名不需翻译）。
class AppLanguage {
  const AppLanguage(this.tag, this.nativeName);

  final String tag;
  final String nativeName;
}

/// 应用支持的界面语言，顺序即语言选择列表的展示顺序
const kAppLanguages = <AppLanguage>[
  AppLanguage('zh', '简体中文'),
  AppLanguage('zh-Hant', '繁體中文'),
  AppLanguage('en', 'English'),
  AppLanguage('ja', '日本語'),
  AppLanguage('ko', '한국어'),
  AppLanguage('fr', 'Français'),
  AppLanguage('de', 'Deutsch'),
  AppLanguage('es', 'Español'),
  AppLanguage('ar', 'العربية'),
  AppLanguage('pt', 'Português'),
  AppLanguage('ru', 'Русский'),
];

/// MaterialApp.supportedLocales
final kSupportedLocales = <Locale>[
  for (final lang in kAppLanguages) localeForLanguageTag(lang.tag),
];

/// 语言 tag → Locale（'zh-Hant' 需要 scriptCode 才能被 Flutter 正确识别）
Locale localeForLanguageTag(String tag) {
  if (tag == 'zh-Hant') {
    return const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');
  }
  return Locale(tag);
}

/// Locale → 语言 tag。繁体按 scriptCode 或地区（TW/HK/MO）判断；
/// 未支持的语言回退 'zh'（应用默认语言）。
String languageTagForLocale(Locale locale) {
  if (locale.languageCode == 'zh') {
    final script = locale.scriptCode;
    final country = locale.countryCode;
    if (script == 'Hant' ||
        country == 'TW' ||
        country == 'HK' ||
        country == 'MO') {
      return 'zh-Hant';
    }
    return 'zh';
  }
  for (final lang in kAppLanguages) {
    if (lang.tag == locale.languageCode) return lang.tag;
  }
  return 'zh';
}

/// 平台 locale 名（如 'zh-Hans_CN'、'zh_TW'、'pt-BR'、'ru_RU'）→ 语言 tag。
/// 用于无 BuildContext 的服务层按系统语言取文案。
String languageTagForLocaleName(String localeName) {
  final normalized = localeName.replaceAll('-', '_');
  final parts = normalized.split('_');
  final language = parts.isNotEmpty ? parts[0] : '';
  String? script;
  String? country;
  for (final part in parts.skip(1)) {
    if (part.length == 4) {
      script = part;
    } else if (part.isNotEmpty) {
      country = part;
    }
  }
  return languageTagForLocale(Locale.fromSubtags(
    languageCode: language,
    scriptCode: script,
    countryCode: country,
  ));
}

/// 无 BuildContext 场景的查表入口：tag → key → 文案（回退 zh → key）。
/// 语言 tag 集合见 [kAppLanguages]。
String lookupString(String tag, String key) =>
    S._stringsByLang[tag]?[key] ?? stringsZh[key] ?? key;

/// 语言 tag → 展示名，找不到时返回 tag 本身
String languageNativeName(String tag) {
  for (final lang in kAppLanguages) {
    if (lang.tag == tag) return lang.nativeName;
  }
  return tag;
}

/// 统一调用入口：`context.tr('key')` / `context.trp('key', {...})`
extension Tr on BuildContext {
  String tr(String key) => S.of(this).t(key);

  String trp(String key, Map<String, String> params) => S.of(this).tp(key, params);
}
