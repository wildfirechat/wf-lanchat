import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_strings.dart';
import '../../services/database.dart';
import '../../utils/avatar_color.dart';

/// 单个会话的搜索命中消息列表弹窗（桌面端）。
///
/// 搜索关键字在某会话命中多条消息时弹出，点击某条消息后关闭弹窗，
/// 由调用方负责跳转定位到该消息。
class SearchHitsDialog extends StatelessWidget {
  /// 会话显示名
  final String conversationName;
  final String keyword;

  /// 命中消息（按时间倒序）
  final List<Message> messages;

  /// 点击某条消息（弹窗已在此回调前关闭）
  final void Function(Message message) onMessageTap;

  const SearchHitsDialog({
    super.key,
    required this.conversationName,
    required this.keyword,
    required this.messages,
    required this.onMessageTap,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: SizedBox(
        width: 480,
        height: 520,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.trp('searchHitsTitle', {'name': conversationName, 'count': '${messages.length}'}),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.separated(
                itemCount: messages.length,
                separatorBuilder: (context, index) =>
                    const Divider(height: 1, indent: 72),
                itemBuilder: (context, index) =>
                    _buildTile(context, messages[index]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTile(BuildContext context, Message message) {
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: avatarColorFor(conversationName),
        child: Text(
          message.isMe ? context.tr('meShort') : context.tr('taShort'),
          style: const TextStyle(color: Colors.white),
        ),
      ),
      title: RichText(
        text: _highlightText(context, _buildPreview(context, message)),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Text(
        _formatTime(message.timestamp),
        style: TextStyle(fontSize: 11, color: Colors.grey[600]),
      ),
      onTap: () {
        Navigator.pop(context);
        onMessageTap(message);
      },
    );
  }

  /// 关键字命中片段红色加粗，与全局消息搜索页一致。
  TextSpan _highlightText(BuildContext context, String text) {
    final lowerKeyword = keyword.toLowerCase();
    final lowerText = text.toLowerCase();
    final spans = <TextSpan>[];
    var start = 0;

    while (true) {
      final index = lowerText.indexOf(lowerKeyword, start);
      if (index < 0 || lowerKeyword.isEmpty) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (index > start) {
        spans.add(TextSpan(text: text.substring(start, index)));
      }
      spans.add(TextSpan(
        text: text.substring(index, index + keyword.length),
        style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold),
      ));
      start = index + keyword.length;
    }

    return TextSpan(
      children: spans,
      style: DefaultTextStyle.of(context).style,
    );
  }

  String _buildPreview(BuildContext context, Message message) {
    return switch (message.type) {
      'image' => '${context.tr('labelImage')} ${message.fileName ?? ''}',
      'audio' => '${context.tr('labelAudio')} ${message.fileName ?? ''}',
      'file' => '${context.tr('labelFile')} ${message.fileName ?? ''}',
      _ => message.content ?? '',
    };
  }

  String _formatTime(int millis) {
    final date = DateTime.fromMillisecondsSinceEpoch(millis);
    final now = DateTime.now();
    if (date.year == now.year && date.month == now.month && date.day == now.day) {
      return DateFormat.Hm().format(date);
    }
    return DateFormat.yMd().add_Hm().format(date);
  }
}
