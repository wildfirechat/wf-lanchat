import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../utils/conversation_preview.dart';
import '../../utils/mention_utils.dart';

/// 会话列表摘要文本：
/// - [draft] 非空时摘要替换为红色 [草稿] 前缀 + 草稿内容（优先级最高）；
/// - 以 [kMentionedMePrefix] 开头（有人@我）时，前缀渲染为红色本地化标签；
/// 摘要里的 i18n 标记（[图片]/通话记录等，见 conversation_preview.dart）
/// 在这里解析为当前界面语言。
class MentionPreviewText extends StatelessWidget {
  final String text;
  final TextStyle? style;

  /// 草稿内容：非空时替代 [text] 展示，并加红色 [草稿] 前缀
  final String? draft;

  const MentionPreviewText(
    this.text, {
    super.key,
    this.style,
    this.draft,
  });

  @override
  Widget build(BuildContext context) {
    final hasDraft = draft != null && draft!.isNotEmpty;
    // 无草稿、无 @我前缀：纯文本快路径
    if (!hasDraft && !text.startsWith(kMentionedMePrefix)) {
      return Text(
        resolveConversationPreview(context, text),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }

    final prefixStyle = (style ?? const TextStyle())
        .copyWith(color: Colors.red, fontWeight: FontWeight.w500);
    final spans = <InlineSpan>[
      if (hasDraft)
        TextSpan(text: '${context.tr('draftTag')} ', style: prefixStyle),
    ];

    if (hasDraft) {
      spans.add(TextSpan(text: draft, style: style));
    } else if (text.startsWith(kMentionedMePrefix)) {
      spans.add(TextSpan(
          text: '${context.tr('mentionedMe')} ', style: prefixStyle));
      spans.add(TextSpan(
        text: resolveConversationPreview(
          context,
          text.substring(kMentionedMePrefix.length),
        ),
        style: style,
      ));
    } else {
      spans.add(TextSpan(
        text: resolveConversationPreview(context, text),
        style: style,
      ));
    }

    return Text.rich(
      TextSpan(children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
