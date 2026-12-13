import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../services/database.dart';

/// 会话操作菜单项：置顶/免打扰/清空消息/删除会话。
///
/// PC 会话列表右键菜单、移动端聊天页标题栏菜单共用。
/// [onDeleted] 在删除会话成功后回调（PC 用来清空选中态，移动端用来退出聊天页）。
List<PopupMenuEntry<String>> buildConversationMenuItems(
  BuildContext context,
  WidgetRef ref,
  Conversation conversation,
  Set<String> mutedSet, {
  VoidCallback? onDeleted,
}) {
  final isMuted = mutedSet.contains(conversation.id);
  return [
    PopupMenuItem<String>(
      value: 'pin',
      child: Row(
        children: [
          Icon(conversation.isPinned ? Icons.push_pin_outlined : Icons.push_pin, size: 18),
          const SizedBox(width: 8),
          Text(conversation.isPinned ? context.tr('unpin') : context.tr('pin')),
        ],
      ),
      onTap: () async {
        await ref
            .read(chatServiceProvider)
            .pinConversation(conversation.id, !conversation.isPinned);
      },
    ),
    PopupMenuItem<String>(
      value: 'mute',
      child: Row(
        children: [
          Icon(isMuted ? Icons.notifications_active : Icons.notifications_off, size: 18),
          const SizedBox(width: 8),
          Text(isMuted ? context.tr('unmute') : context.tr('mute')),
        ],
      ),
      onTap: () async {
        await ref
            .read(chatServiceProvider)
            .setConversationMuted(conversation.id, !isMuted);
      },
    ),
    PopupMenuItem<String>(
      value: 'clear',
      child: Row(
        children: [
          const Icon(Icons.cleaning_services, size: 18),
          const SizedBox(width: 8),
          Text(context.tr('clearMessages')),
        ],
      ),
      onTap: () async {
        await ref.read(chatServiceProvider).clearConversationMessages(conversation.id);
      },
    ),
    PopupMenuItem<String>(
      value: 'delete',
      child: Row(
        children: [
          const Icon(Icons.delete, size: 18, color: Colors.red),
          const SizedBox(width: 8),
          Text(context.tr('deleteConversation'), style: const TextStyle(color: Colors.red)),
        ],
      ),
      onTap: () => showDeleteConversationDialog(
        context,
        ref,
        conversation,
        onDeleted: onDeleted,
      ),
    ),
  ];
}

/// 删除会话确认对话框，删除成功后回调 [onDeleted]。
void showDeleteConversationDialog(
  BuildContext context,
  WidgetRef ref,
  Conversation conversation, {
  VoidCallback? onDeleted,
}) {
  final displayName =
      conversation.displayName?.isNotEmpty == true ? conversation.displayName! : context.tr('user');
  showDialog(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(context.tr('deleteConversation')),
      content: Text(context.trp('confirmDeleteConversation', {'name': displayName})),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(context.tr('cancel')),
        ),
        TextButton(
          onPressed: () async {
            Navigator.pop(dialogContext);
            await ref.read(chatServiceProvider).deleteConversation(conversation.id);
            onDeleted?.call();
          },
          child: Text(context.tr('delete'), style: const TextStyle(color: Colors.red)),
        ),
      ],
    ),
  );
}
