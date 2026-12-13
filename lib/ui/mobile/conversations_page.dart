import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';

import '../../models/online_device.dart';
import '../../services/database.dart';
import '../../theme/app_colors.dart';
import '../../utils/conversation_preview.dart';
import '../widgets/create_group_view.dart';
import '../widgets/conversation_avatar.dart';
import '../widgets/conversation_send_state_badge.dart';
import '../widgets/device_avatar.dart';
import '../widgets/group_avatar.dart';
import '../widgets/mention_preview_text.dart';
import '../widgets/search_hits_dialog.dart';
import 'chat_page.dart';
import 'group_chat_page.dart';

/// 消息列表页
class ConversationsPage extends ConsumerStatefulWidget {
  const ConversationsPage({super.key});

  @override
  ConsumerState<ConversationsPage> createState() => _ConversationsPageState();
}

class _ConversationsPageState extends ConsumerState<ConversationsPage> {
  /// 会话搜索框控制器（选中搜索结果后清空搜索状态用）
  final TextEditingController _searchController = TextEditingController();
  String _searchText = '';

  /// 会话搜索的消息命中结果：conversationId -> 命中消息（时间倒序），防抖更新
  Map<String, List<Message>> _searchHits = {};
  Timer? _searchDebounce;

  /// 消息跳转请求序号（保证重复点击同一条也能触发）
  int _jumpNonce = 0;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final conversationsAsync = ref.watch(conversationsProvider);
    final mutedAsync = ref.watch(mutedConversationsProvider);
    final onlineDevicesAsync = ref.watch(onlineDevicesProvider);
    final mutedSet = mutedAsync.valueOrNull ?? {};
    final onlineMap = <String, OnlineDevice>{
      for (final d in onlineDevicesAsync.valueOrNull ?? []) d.deviceId: d,
    };

    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('messages')),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: context.tr('createGroup'),
            onPressed: () => showCreateGroupDialog(
              context,
              onCreated: (group) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => GroupChatPage(groupId: group.groupId),
                  ),
                );
              },
              // 只选 1 人：不建群，打开该用户的单聊页面
              onOpenSingleChat: (deviceId) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ChatPage(conversationId: deviceId),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          _buildSearchBox(),
          Expanded(
            child: conversationsAsync.when(
              data: (conversations) =>
                  _buildList(context, ref, conversations, mutedSet, onlineMap),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, stack) => Center(child: Text(context.trp('loadFailed', {'error': '$err'}))),
            ),
          ),
        ],
      ),
    );
  }

  /// 会话列表顶部的搜索框（与桌面端一致的搜索行为）
  Widget _buildSearchBox() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: SizedBox(
        height: 36,
        child: TextField(
          controller: _searchController,
          decoration: InputDecoration(
            hintText: context.tr('searchConversations'),
            hintStyle: TextStyle(fontSize: 14, color: context.colors.textSecondary),
            prefixIcon: Icon(Icons.search, size: 20, color: context.colors.textSecondary),
            prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            filled: true,
            fillColor: context.colors.searchBg,
            contentPadding: EdgeInsets.zero,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide.none,
            ),
          ),
          onChanged: _onSearchChanged,
        ),
      ),
    );
  }

  /// 会话搜索：除内存过滤会话名/摘要外，防抖检索消息内容并按会话分组。
  void _onSearchChanged(String value) {
    final keyword = value.trim();
    setState(() => _searchText = keyword);
    _searchDebounce?.cancel();
    if (keyword.isEmpty) {
      setState(() => _searchHits = {});
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 300), () async {
      final messages =
          await ref.read(chatServiceProvider).searchMessageContents(keyword);
      if (!mounted || _searchText != keyword) return;
      final grouped = <String, List<Message>>{};
      for (final m in messages) {
        grouped.putIfAbsent(m.conversationId, () => []).add(m);
      }
      setState(() => _searchHits = grouped);
    });
  }

  /// 清空会话搜索：搜索框文本、关键字与命中分组一并复位。
  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _searchText = '';
      _searchHits = {};
    });
  }

  /// 请求 ChatPanel 定位到会话中的某条消息（滚动 + 高亮）。
  void _jumpToMessage(String conversationId, String messageId) {
    ref.read(messageJumpProvider.notifier).state =
        MessageJump(conversationId, messageId, _jumpNonce++);
  }

  /// 命中消息的单行摘要（与消息搜索页口径一致）
  String _messagePreviewText(Message message) {
    return switch (message.type) {
      'image' => '${context.tr('labelImage')} ${message.fileName ?? ''}',
      'audio' => '${context.tr('labelAudio')} ${message.fileName ?? ''}',
      'file' => '${context.tr('labelFile')} ${message.fileName ?? ''}',
      _ => message.content ?? '',
    };
  }

  Widget _buildList(
    BuildContext context,
    WidgetRef ref,
    List<Conversation> conversations,
    Set<String> mutedSet,
    Map<String, OnlineDevice> onlineMap,
  ) {
    // 黑名单设备的会话不显示（只能去黑名单列表找到）
    final blockedIds = ref.watch(blockedDevicesProvider).valueOrNull ?? {};
    // 草稿表与发送状态：驱动摘要前的 [草稿] 与行尾的状态小图标
    // （failed=红色感叹号：发送失败/被拒收；pending=橙色时钟：对方不在线等待重试）
    final drafts = ref.watch(conversationDraftsProvider);
    final sendStates =
        ref.watch(conversationSendStatesProvider).valueOrNull ??
            const <String, String>{};
    conversations = conversations
        .where((c) =>
            c.id.startsWith('group:') || !blockedIds.contains(c.id))
        .toList();
    if (conversations.isEmpty) {
      return Center(child: Text(context.tr('noMessages')));
    }

    final keyword = _searchText.toLowerCase();
    final filtered = conversations.where((c) {
      if (keyword.isEmpty) return true;
      final name = c.displayName?.toLowerCase() ?? '';
      final preview =
          conversationPreviewText(context, c.lastMessagePreview).toLowerCase();
      // 会话名/摘要命中，或会话内有消息内容命中
      return name.contains(keyword) ||
          preview.contains(keyword) ||
          _searchHits.containsKey(c.id);
    }).toList();

    if (filtered.isEmpty) {
      return Center(child: Text(context.tr('noMatchConversations')));
    }

    return ListView.separated(
      itemCount: filtered.length,
      // 分隔线从标题文本起始位置开始，到右侧边缘（微信风格）：
      // 16 内边距 + 44 头像 + 16 间距 = 76
      separatorBuilder: (context, index) =>
          Divider(height: 1, indent: 76, color: context.colors.listDivider),
      itemBuilder: (context, index) {
        final conversation = filtered[index];
        final displayName = conversation.displayName?.isNotEmpty == true
            ? conversation.displayName!
            : context.tr('user');
        final isGroup = conversation.id.startsWith('group:');
        // 单聊在线状态由头像右下角的状态点表达（绿/灰），条目不再压灰；
        // 群会话没有"在线"概念，不显示状态点
        final peerOnline = onlineMap[conversation.id] != null;
        final isMuted = mutedSet.contains(conversation.id);
        // 该会话的发送状态：failed（发送失败）/ pending（对方不在线，等待重试）/ null
        final sendState = sendStates[conversation.id];
        // 搜索命中的消息：1 条显示该消息摘要，多条显示命中条数
        final hits = _searchText.isEmpty ? null : _searchHits[conversation.id];
        // 草稿：非搜索状态优先于消息摘要与"正在输入"显示
        final draft = _searchText.isEmpty ? drafts[conversation.id] : null;
        // 对方正在输入：非搜索状态优先于消息摘要显示（群聊不做 typing，跳过）
        final isTyping = draft == null &&
            !isGroup &&
            _searchText.isEmpty &&
            ref.watch(typingProvider(conversation.id));
        final subtitleText = isTyping
            ? context.tr('typing')
            : hits == null
                ? conversationPreviewText(context, conversation.lastMessagePreview)
                : hits.length == 1
                    ? _messagePreviewText(hits.first)
                    : context.trp('relatedMessages', {'count': '${hits.length}'});

        return Dismissible(
          key: ValueKey(conversation.id),
          direction: DismissDirection.endToStart,
          background: Container(
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 20),
            color: Colors.red,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.delete, color: Colors.white),
                const SizedBox(width: 8),
                Text(context.tr('delete'), style: const TextStyle(color: Colors.white)),
              ],
            ),
          ),
          confirmDismiss: (_) async {
            return await _showDeleteConfirm(context, ref, conversation);
          },
          onDismissed: (_) async {
            await ref.read(chatServiceProvider).deleteConversation(conversation.id);
          },
          // 自定义行布局：名字/摘要与头像顶部对齐（ListTileTitleAlignment.top
          // 只影响 leading 位置，标题仍按 M3 规范定位，无法真正顶对齐），
          // 行高由内容决定，全局字体放大时自动增高不溢出
          child: Material(
            // 置顶用底色区分（与桌面端一致），不再显示置顶图标
            color: conversation.isPinned
                ? context.colors.cellTopDesktop
                : Colors.transparent,
            child: InkWell(
              onTap: () => _onConversationTap(context, conversation, displayName, hits),
              onLongPress: () => _showConversationMenu(context, ref, conversation, mutedSet),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ConversationAvatar(
                      avatar: isGroup
                          ? GroupAvatar(
                              groupId: conversation.id.substring(6), size: 44)
                          : DeviceAvatar(
                              name: displayName,
                              deviceId: conversation.id,
                              radius: 22,
                              showOnlineDot: true,
                              showOfflineDot: false,
                              isOnline: peerOnline,
                            ),
                      unreadCount: conversation.unreadCount,
                      isMuted: isMuted,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 17),
                          ),
                          const SizedBox(height: 2),
                          MentionPreviewText(
                            subtitleText,
                            draft: draft,
                            style: TextStyle(
                              fontSize: 14,
                              // 副标题用次级灰与标题区分（"正在输入"用 accent 色）
                              color: isTyping
                                  ? context.colors.accent
                                  : context.colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          _formatTime(conversation.updatedAt),
                          style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                        ),
                        // 行尾状态图标：发送状态（感叹号/时钟，悬停或长按看说明）+ 静音；
                        // 未读角标在头像右上角
                        if (sendState != null || isMuted)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (sendState != null)
                                  ConversationSendStateBadge(state: sendState),
                                if (sendState != null && isMuted)
                                  const SizedBox(width: 4),
                                if (isMuted)
                                  const Icon(
                                    Icons.notifications_off_outlined,
                                    size: 14,
                                    color: Colors.grey,
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 会话点击：搜索命中时单条直接定位、多条弹窗选择（群会话同样支持定位）
  void _onConversationTap(
    BuildContext context,
    Conversation conversation,
    String displayName,
    List<Message>? hits,
  ) {
    if (hits != null && hits.isNotEmpty) {
      if (hits.length == 1) {
        _openChat(context, conversation.id);
        _jumpToMessage(conversation.id, hits.first.id);
        _clearSearch();
      } else {
        showDialog(
          context: context,
          builder: (dialogContext) => SearchHitsDialog(
            conversationName: displayName,
            keyword: _searchText,
            messages: hits,
            onMessageTap: (message) {
              _openChat(context, message.conversationId);
              _jumpToMessage(message.conversationId, message.id);
              _clearSearch();
            },
          ),
        );
      }
      return;
    }
    _openChat(context, conversation.id);
  }

  void _openChat(BuildContext context, String conversationId) {
    if (conversationId.startsWith('group:')) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => GroupChatPage(groupId: conversationId.substring(6)),
        ),
      );
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatPage(conversationId: conversationId),
      ),
    );
  }

  void _showConversationMenu(
    BuildContext context,
    WidgetRef ref,
    Conversation conversation,
    Set<String> mutedSet,
  ) {
    final isMuted = mutedSet.contains(conversation.id);

    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(conversation.isPinned ? Icons.push_pin_outlined : Icons.push_pin),
              title: Text(conversation.isPinned ? context.tr('unpin') : context.tr('pin')),
              onTap: () async {
                Navigator.pop(context);
                await ref
                    .read(chatServiceProvider)
                    .pinConversation(conversation.id, !conversation.isPinned);
              },
            ),
            ListTile(
              leading: Icon(isMuted ? Icons.notifications_active : Icons.notifications_off),
              title: Text(isMuted ? context.tr('unmute') : context.tr('mute')),
              onTap: () async {
                Navigator.pop(context);
                await ref
                    .read(chatServiceProvider)
                    .setConversationMuted(conversation.id, !isMuted);
              },
            ),
            ListTile(
              leading: const Icon(Icons.cleaning_services),
              title: Text(context.tr('clearMessages')),
              onTap: () async {
                Navigator.pop(context);
                await ref.read(chatServiceProvider).clearConversationMessages(conversation.id);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete, color: Colors.red),
              title: Text(context.tr('deleteConversation'), style: const TextStyle(color: Colors.red)),
              onTap: () {
                Navigator.pop(context);
                _showDeleteDialog(context, ref, conversation);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<bool> _showDeleteConfirm(
    BuildContext context,
    WidgetRef ref,
    Conversation conversation,
  ) async {
    final displayName = conversation.displayName?.isNotEmpty == true
        ? conversation.displayName!
        : context.tr('user');
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('deleteConversation')),
        content: Text(context.trp('confirmDeleteConversation', {'name': displayName})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('delete'), style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  void _showDeleteDialog(
    BuildContext context,
    WidgetRef ref,
    Conversation conversation,
  ) {
    final displayName = conversation.displayName?.isNotEmpty == true
        ? conversation.displayName!
        : context.tr('user');
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('deleteConversation')),
        content: Text(context.trp('confirmDeleteConversation', {'name': displayName})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(context);
              await ref.read(chatServiceProvider).deleteConversation(conversation.id);
            },
            child: Text(context.tr('delete'), style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  String _formatTime(int? millis) {
    if (millis == null) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(millis);
    final now = DateTime.now();
    if (date.year == now.year && date.month == now.month && date.day == now.day) {
      return DateFormat.Hm().format(date);
    }
    return DateFormat.Md().format(date);
  }
}
