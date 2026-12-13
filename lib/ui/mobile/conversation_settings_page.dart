import 'package:flutter/material.dart';
import '../../l10n/app_strings.dart';

import '../widgets/conversation_settings_panel.dart';
import 'chat_page.dart';
import 'group_chat_page.dart';

/// 移动端会话设置页：内容与桌面端会话设置侧栏一致
///（群成员宫格 +/−、群名、置顶/免打扰/清空/导出/删除/退群）。
class ConversationSettingsPage extends StatelessWidget {
  final String conversationId;

  const ConversationSettingsPage({super.key, required this.conversationId});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('conversationSettings'))),
      body: ConversationSettingsView(
        conversationId: conversationId,
        // 删除会话/退群后连退两级（设置页 + 聊天页）回到会话列表
        onDeleted: () {
          Navigator.of(context).pop();
          Navigator.of(context).pop();
        },
        // 从单聊设置发起建群/单聊：关掉设置页，打开目标会话
        onOpenConversation: (id) {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => id.startsWith('group:')
                  ? GroupChatPage(groupId: id.substring(6))
                  : ChatPage(conversationId: id),
            ),
          );
        },
      ),
    );
  }
}
