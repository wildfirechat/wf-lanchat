// 多语言完整性校验：所有语言文件的 key 集合与 zh 一致，
// 且每条译文的 {placeholder} 占位符集合与 zh 原文一致。
import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/l10n/strings_ar.dart';
import 'package:wflanchat/l10n/strings_de.dart';
import 'package:wflanchat/l10n/strings_en.dart';
import 'package:wflanchat/l10n/strings_es.dart';
import 'package:wflanchat/l10n/strings_fr.dart';
import 'package:wflanchat/l10n/strings_ja.dart';
import 'package:wflanchat/l10n/strings_ko.dart';
import 'package:wflanchat/l10n/strings_pt.dart';
import 'package:wflanchat/l10n/strings_ru.dart';
import 'package:wflanchat/l10n/strings_zh.dart';
import 'package:wflanchat/l10n/strings_zh_hant.dart';

Set<String> _placeholders(String s) =>
    RegExp(r'\{(\w+)\}').allMatches(s).map((m) => m.group(1)!).toSet();

void main() {
  final languages = <String, Map<String, String>>{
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

  for (final entry in languages.entries) {
    group(entry.key, () {
      test('key 集合与 zh 一致', () {
        final missing = stringsZh.keys.toSet()..removeAll(entry.value.keys);
        final extra = entry.value.keys.toSet()..removeAll(stringsZh.keys);
        expect(missing, isEmpty, reason: '缺少 key: $missing');
        expect(extra, isEmpty, reason: '多余 key: $extra');
      });

      test('每条译文的占位符与 zh 一致', () {
        final mismatches = <String>[];
        for (final e in stringsZh.entries) {
          final translated = entry.value[e.key];
          if (translated == null) continue;
          final expected = _placeholders(e.value);
          final actual = _placeholders(translated);
          if (expected.length != actual.length ||
              !expected.containsAll(actual)) {
            mismatches.add('${e.key}: 期望 $expected 实际 $actual');
          }
        }
        expect(mismatches, isEmpty, reason: mismatches.join('\n'));
      });

      test('没有遗留英文占位（与 en 完全相同的非短词条数）', () {
        if (entry.key == 'en') return; // en 本身是参照物，不检查
        // 允许少量词条天然相同（如 'OK'、协议名），但整文件不应大面积与 en 重复
        final same = stringsZh.keys
            .where((k) =>
                entry.value[k] != null &&
                entry.value[k] == stringsEn[k] &&
                (stringsEn[k]?.length ?? 0) > 12)
            .toList();
        expect(same.length, lessThan(10),
            reason: '疑似未翻译（与 en 相同）: $same');
      });
    });
  }
}
