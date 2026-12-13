import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../l10n/app_strings.dart';
import 'call_log_format.dart';
import 'group_system_message.dart';
import 'mention_utils.dart';

/// 会话摘要（Conversations.lastMessagePreview）的语言中立标记编解码。
///
/// 服务层生成的结构化摘要（[图片]/[语音]/[文件]/通话记录/群系统消息）
/// 不落具体语言的文本，而是落以 [kPreviewMarkerPrefix] 开头的标记串：
/// UI 展示时按当前界面语言解析（[resolveConversationPreview]），
/// 服务层的瞬态场景（系统通知）用 trServicePreview 解析。
/// 这样切换语言、系统语言与界面语言不一致时摘要都不会错乱。
/// 用户发送的文本消息摘要原样存储（不带标记前缀），解析时原样返回。
const String kPreviewMarkerPrefix = '';

/// 是否是摘要标记串
bool isPreviewMarker(String preview) =>
    preview.startsWith(kPreviewMarkerPrefix);

// ---------------------------------------------------------- 服务层：生成标记

/// 图片消息摘要标记
String previewMarkerImage() => '${kPreviewMarkerPrefix}img';

/// 语音消息摘要标记
String previewMarkerAudio() => '${kPreviewMarkerPrefix}aud';

/// 文件消息摘要标记（带文件名，文件名有识别价值）
String previewMarkerFile(String fileName) =>
    '${kPreviewMarkerPrefix}file\n$fileName';

/// 通话记录摘要标记（[isMe] 区分主叫/被叫视角，解析时文案不同）
String previewMarkerCall({
  required bool audioOnly,
  required int durationSec,
  required String result,
  required bool isMe,
}) =>
    '${kPreviewMarkerPrefix}call\n${jsonEncode({
          'a': audioOnly,
          'd': durationSec,
          'r': result,
          'me': isMe,
        })}';

/// 群系统消息摘要标记（content 本身是结构化 JSON，展示时渲染）
String previewMarkerGroupSystem(String content) =>
    '${kPreviewMarkerPrefix}gsys\n$content';

// ---------------------------------------------------------- 解析为文案

/// 把摘要标记解析为文案。[t]/[tp] 为取文案函数：UI 层传 context.tr/trp，
/// 服务层传 trService。非标记串（用户文本/旧版本已本地化的文本）原样返回。
String resolvePreview(
  String preview, {
  required String Function(String key) t,
  required String Function(String key, Map<String, String> params) tp,
}) {
  if (!isPreviewMarker(preview)) return preview;
  final nl = preview.indexOf('\n');
  final kind = nl < 0 ? preview.substring(1) : preview.substring(1, nl);
  final payload = nl < 0 ? '' : preview.substring(nl + 1);
  switch (kind) {
    case 'img':
      return t('labelImage');
    case 'aud':
      return t('labelAudio');
    case 'file':
      return '${t('labelFile')} $payload';
    case 'call':
      try {
        final map = (jsonDecode(payload) as Map).cast<String, dynamic>();
        final info = CallLogInfo(
          audioOnly: map['a'] as bool? ?? true,
          durationSec: map['d'] as int? ?? 0,
          result: map['r'] as String? ?? CallLogResult.failed,
        );
        return callLogDisplayText(
          info,
          isMe: map['me'] as bool? ?? false,
          labels: callLogLabelsFromTr(t),
        );
      } catch (_) {
        return payload;
      }
    case 'gsys':
      return renderGroupSystemMessage(payload, t: t, tp: tp);
    default:
      return payload.isEmpty ? preview : payload;
  }
}

/// 通话记录展示文案的统一构造（UI 层传 context.tr，服务层传 trService），
/// 避免各调用点重复映射 key
CallLogLabels callLogLabelsFromTr(String Function(String key) t) =>
    CallLogLabels(
      voiceCall: t('voiceCall'),
      videoCall: t('videoCall'),
      cancelled: t('callCancelled'),
      missed: t('callMissed'),
      peerRejected: t('callPeerRejected'),
      rejected: t('callRejected'),
      peerBusy: t('callPeerBusy'),
      busy: t('callBusy'),
      failed: t('callFailed'),
    );

/// UI 层：解析会话摘要为当前界面语言
String resolveConversationPreview(BuildContext context, String preview) =>
    resolvePreview(preview, t: context.tr, tp: context.trp);

/// 纯文本版摘要（转发选择器、搜索结果等不要"有人@我"红字样式的场景）：
/// 剥离提及前缀 + 解析标记
String conversationPreviewText(BuildContext context, String? preview) {
  if (preview == null) return '';
  final body = preview.startsWith(kMentionedMePrefix)
      ? preview.substring(kMentionedMePrefix.length)
      : preview;
  return resolveConversationPreview(context, body);
}
