import 'dart:convert';

/// 通话记录消息（type='call'）的内容编解码与展示文案。
///
/// 通话记录由主叫生成并同步给被叫，双方按各自视角渲染同一条结构化内容：
/// content 为 JSON：`{"a": 是否纯语音, "d": 通话时长秒, "r": 结果}`。

/// 通话记录结果
class CallLogResult {
  static const completed = 'completed'; // 已接通，durationSec 有效
  static const cancelled = 'cancelled'; // 主叫接通前取消（被叫视角为未接听）
  static const rejected = 'rejected'; // 被叫拒接
  static const busy = 'busy'; // 被叫忙
  static const timeout = 'timeout'; // 超时未接听
  static const failed = 'failed'; // 媒体/信令错误
}

class CallLogInfo {
  final bool audioOnly;
  final int durationSec;
  final String result;

  const CallLogInfo({
    required this.audioOnly,
    required this.durationSec,
    required this.result,
  });
}

/// 编码为消息 content
String encodeCallLogContent({
  required bool audioOnly,
  required int durationSec,
  required String result,
}) {
  return jsonEncode({'a': audioOnly, 'd': durationSec, 'r': result});
}

/// 解析消息 content；旧版本的纯文本记录或非法内容返回 null
CallLogInfo? parseCallLogContent(String? content) {
  if (content == null || content.isEmpty) return null;
  try {
    final map = jsonDecode(content) as Map<String, dynamic>;
    return CallLogInfo(
      audioOnly: map['a'] as bool? ?? true,
      durationSec: map['d'] as int? ?? 0,
      result: map['r'] as String? ?? CallLogResult.failed,
    );
  } catch (_) {
    return null;
  }
}

/// 通话记录的全部展示文案。本文件不依赖 Flutter/l10n，
/// 由调用方按当前语言构造（UI 层用 context.tr，服务层用 trService）。
class CallLogLabels {
  final String voiceCall;
  final String videoCall;
  final String cancelled;
  final String missed;
  final String peerRejected;
  final String rejected;
  final String peerBusy;
  final String busy;
  final String failed;

  const CallLogLabels({
    required this.voiceCall,
    required this.videoCall,
    required this.cancelled,
    required this.missed,
    required this.peerRejected,
    required this.rejected,
    required this.peerBusy,
    required this.busy,
    required this.failed,
  });
}

/// 展示文案。[isMe] 为消息是否本端发出（即本端是否主叫）。
/// [fallback]：解析失败时（旧版本数据）原样展示的内容。
String callLogDisplayText(
  CallLogInfo? info, {
  required bool isMe,
  String? fallback,
  required CallLogLabels labels,
}) {
  if (info == null) return fallback ?? '';
  final kind = info.audioOnly ? labels.voiceCall : labels.videoCall;
  return switch (info.result) {
    CallLogResult.completed => '$kind ${_formatCallDuration(info.durationSec)}',
    CallLogResult.cancelled => '$kind ${isMe ? labels.cancelled : labels.missed}',
    CallLogResult.rejected => '$kind ${isMe ? labels.peerRejected : labels.rejected}',
    CallLogResult.busy => '$kind ${isMe ? labels.peerBusy : labels.busy}',
    CallLogResult.timeout => '$kind ${labels.missed}',
    _ => '$kind ${labels.failed}',
  };
}

String _formatCallDuration(int seconds) {
  final m = (seconds ~/ 60).toString().padLeft(2, '0');
  final s = (seconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}
