/// @提及相关的纯函数工具：发送时的提及扫描、气泡渲染的提及分段。
/// 协议/存储约定：mentions 为 deviceId 列表，特殊值 [kMentionAllId] 表示@所有人；
/// 消息 content 里保留 `@昵称 `/`@所有人 ` 纯文本，显示与高亮都基于它。
library;

/// mentions 列表中表示"@所有人"的特殊值
const String kMentionAllId = 'all';

/// 会话摘要里"有人@我"的前缀（写入 Conversations.lastMessagePreview，
/// UI 按此前缀识别并渲染为红色；已读时剥离）。服务层无法做 l10n，
/// 与群名兜底'群聊'等先例一致，固定中文。
const String kMentionedMePrefix = '[有人@我] ';

/// 从待发文本扫描被@的成员：检测到 `@allLabel` 记 [kMentionAllId]；
/// 成员按昵称最长优先匹配（昵称互为前缀时长的优先），返回去重后的 deviceId 列表。
List<String> extractMentions(
  String text,
  Map<String, String> memberNames, {
  required String allLabel,
}) {
  final mentions = <String>{};
  if (text.contains('@$allLabel')) mentions.add(kMentionAllId);

  final entries = memberNames.entries.toList()
    ..sort((a, b) => b.value.length.compareTo(a.value.length));
  for (final e in entries) {
    if (e.value.isNotEmpty && text.contains('@${e.value}')) {
      mentions.add(e.key);
    }
  }
  return mentions.toList();
}

/// 把消息文本按@提及分段：命中 `@昵称`/`@allLabel` 的片段标记 isMention=true，
/// 供气泡 Text.rich 高亮。提及文本按长度降序匹配（长的优先）。
/// [mentionTexts] 为可高亮的昵称集合（不含 @ 前缀），通常含 allLabel。
List<({String text, bool isMention})> splitByMentions(
  String text,
  Set<String> mentionTexts,
) {
  final names = mentionTexts.where((n) => n.isNotEmpty).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  if (names.isEmpty || !text.contains('@')) {
    return [(text: text, isMention: false)];
  }

  final segments = <({String text, bool isMention})>[];
  var plainStart = 0;
  var i = 0;
  while (i < text.length) {
    if (text[i] == '@') {
      String? matched;
      for (final name in names) {
        if (text.startsWith(name, i + 1)) {
          matched = name;
          break;
        }
      }
      if (matched != null) {
        if (i > plainStart) {
          segments.add(
              (text: text.substring(plainStart, i), isMention: false));
        }
        final end = i + 1 + matched.length;
        segments.add((text: text.substring(i, end), isMention: true));
        i = end;
        plainStart = end;
        continue;
      }
    }
    i++;
  }
  if (plainStart < text.length) {
    segments.add((text: text.substring(plainStart), isMention: false));
  }
  return segments;
}
