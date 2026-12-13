import 'dart:convert';

/// 群系统消息（type='system'）的结构化内容编解码与本地化渲染。
///
/// content 为 JSON：
/// - `{"sys":"created"}`                    群聊已创建
/// - `{"sys":"kicked","name":...}`          成员被移出
/// - `{"sys":"joined","names":[...]}`       成员加入（可多人）
/// - `{"sys":"left","name":...}`            成员退群
///
/// 旧版本（以及未来未知事件）为纯文本，[parseGroupSystemMessage] 返回 null，
/// 调用方原样展示 content 即可。

/// 编码系统消息事件为 content 字符串
String encodeGroupSystemMessage(
  String event, {
  String? name,
  List<String>? names,
}) {
  return jsonEncode({
    'sys': event,
    if (name != null) 'name': name,
    if (names != null) 'names': names,
  });
}

/// 解析结构化系统消息；纯文本/非法内容返回 null
Map<String, dynamic>? parseGroupSystemMessage(String? content) {
  if (content == null || content.isEmpty || !content.startsWith('{')) {
    return null;
  }
  try {
    final map = jsonDecode(content);
    if (map is Map<String, dynamic> && map['sys'] is String) return map;
  } catch (_) {
    // 非 JSON，按旧版纯文本处理
  }
  return null;
}

/// 渲染系统消息为当前语言文案。结构化事件按事件类型渲染；
/// 纯文本（旧数据/未知事件）原样返回。
///
/// [t]/[tp] 为取文案函数：UI 层传 `context.tr`/`context.trp`，
/// 服务层传 `trService`（`trService(key)` / `trService(key, params)`）。
String renderGroupSystemMessage(
  String content, {
  required String Function(String key) t,
  required String Function(String key, Map<String, String> params) tp,
}) {
  final map = parseGroupSystemMessage(content);
  if (map == null) return content;
  final name = map['name'] as String? ?? '';
  final names = (map['names'] as List?)
          ?.whereType<String>()
          .toList()
          .join(t('nameListSeparator')) ??
      '';
  return switch (map['sys']) {
    'created' => t('sysGroupCreated'),
    'kicked' => tp('sysGroupKicked', {'name': name}),
    'joined' => tp('sysGroupJoined', {'names': names}),
    'left' => tp('sysGroupLeft', {'name': name}),
    _ => content,
  };
}
