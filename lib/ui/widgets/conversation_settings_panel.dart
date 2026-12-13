import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../services/database.dart';
import '../../theme/app_colors.dart';
import 'add_members_dialog.dart';
import 'conversation_menu.dart';
import 'create_group_view.dart';
import 'device_avatar.dart';
import 'small_switch.dart';
import 'app_toast.dart';

/// 会话设置侧栏（桌面端）：聊天区右侧悬浮展开，仿微信 PC 会话设置面板。
/// 内容为 [ConversationSettingsView]，与移动端会话设置页共用。
class ConversationSettingsPanel extends ConsumerWidget {
  final String conversationId;
  final VoidCallback onClose;

  /// 删除会话/退出群聊后的回调（桌面端清空选中态）
  final VoidCallback? onDeleted;

  /// 需要跳转到某个会话时的回调（从单聊设置发起建群/单聊后跳转）
  final void Function(String conversationId)? onOpenConversation;

  const ConversationSettingsPanel({
    super.key,
    required this.conversationId,
    required this.onClose,
    this.onDeleted,
    this.onOpenConversation,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    return Container(
      width: 300,
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: colors.hairline, width: 0.5)),
      ),
      // 面板背景用 Material 承载：ListTile 的 ink 才能画在面板背景之上，
      // 否则 debug 下会触发 "ListTile background color ... invisible" 断言
      child: Material(
        color: colors.middleBgDesktop,
        child: Column(
        children: [
          SizedBox(
            height: 60,
            child: Row(
              children: [
                const SizedBox(width: 16),
                Text(
                  context.tr('conversationSettings'),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: Icon(Icons.close,
                      size: 18, color: colors.iconSecondary),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ConversationSettingsView(
              conversationId: conversationId,
              onDeleted: onDeleted,
              onOpenConversation: onOpenConversation,
            ),
          ),
        ],
        ),
      ),
    );
  }
}

/// 会话设置内容（桌面端侧栏、移动端会话设置页共用）。
///
/// - 群会话：顶部群成员宫格（含 + 添加 / − 移出），下面是群名与设置项；
///   普通成员点 + 提示需要群主，点 − 不显示；群主可添加/移出
/// - 单人会话：顶部对方头像 + + 按钮（点 + 发起群聊，对方已预选），
///   下面是置顶/免打扰开关 + 清空/导出/删除
class ConversationSettingsView extends ConsumerStatefulWidget {
  final String conversationId;

  /// 删除会话/退出群聊后的回调
  final VoidCallback? onDeleted;

  /// 需要跳转到某个会话时的回调（从单聊设置发起建群/单聊后跳转）
  final void Function(String conversationId)? onOpenConversation;

  const ConversationSettingsView({
    super.key,
    required this.conversationId,
    this.onDeleted,
    this.onOpenConversation,
  });

  @override
  ConsumerState<ConversationSettingsView> createState() =>
      _ConversationSettingsViewState();
}

class _ConversationSettingsViewState
    extends ConsumerState<ConversationSettingsView> {
  /// 移出模式：群主点 − 后成员头像右上角出现红色减号，点成员确认移出
  bool _kickMode = false;

  bool get _isGroup => widget.conversationId.startsWith('group:');
  String get _groupId => widget.conversationId.substring(6);

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_isGroup) ..._buildGroupSections(),
        if (!_isGroup) ..._buildPeerProfileSection(),
        ..._buildCommonSections(),
      ],
    );
  }

  /// 单人会话：与群成员宫格同款 —— 对方头像单元 + + 添加按钮
  ///（点 + 发起群聊，对方已预选）
  List<Widget> _buildPeerProfileSection() {
    final conversationId = widget.conversationId;
    final conversation =
        ref.watch(conversationProvider(conversationId)).valueOrNull;
    final displayName = conversation?.displayName?.isNotEmpty == true
        ? conversation!.displayName!
        : context.tr('user');
    final isOnline = ref
            .watch(onlineDevicesProvider)
            .valueOrNull
            ?.any((d) => d.deviceId == conversationId) ??
        false;

    return [
      Wrap(
        spacing: 8,
        runSpacing: 12,
        children: [
          SizedBox(
            width: 64,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DeviceAvatar(
                  name: displayName,
                  deviceId: conversationId,
                  radius: 22,
                  showOnlineDot: true,
                  isOnline: isOnline,
                ),
                const SizedBox(height: 4),
                Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
              ],
            ),
          ),
          _buildActionCell(
            icon: Icons.add,
            label: context.tr('add'),
            onTap: _openCreateGroup,
          ),
        ],
      ),
      const SizedBox(height: 16),
      const Divider(height: 1),
      const SizedBox(height: 16),
    ];
  }

  /// 从单聊设置发起群聊：对方已预选；只再勾 0 人（即只剩对方 1 人）
  /// 时回到单聊，勾了其他人则创建群组并跳转
  void _openCreateGroup() {
    final peerId = widget.conversationId;
    showCreateGroupDialog(
      context,
      initialSelectedIds: {peerId},
      onCreated: (group) =>
          widget.onOpenConversation?.call(groupConversationId(group.groupId)),
      onOpenSingleChat: (deviceId) =>
          widget.onOpenConversation?.call(deviceId),
    );
  }

  // ---------------------------------------------------------------------------
  // 群会话：成员宫格 + 群名
  // ---------------------------------------------------------------------------

  List<Widget> _buildGroupSections() {
    final groupId = _groupId;
    final group = ref.watch(groupProvider(groupId)).valueOrNull;
    // 群主固定排在成员宫格第一个，其余保持原有顺序（Dart sort 不稳定，
    // 用两段拼接保证）
    final rawMembers =
        ref.watch(groupMembersProvider(groupId)).valueOrNull ?? [];
    final members = [
      for (final m in rawMembers)
        if (m.role == 'owner') m,
      for (final m in rawMembers)
        if (m.role != 'owner') m,
    ];
    final isOwner = ref.watch(isGroupOwnerProvider(groupId));
    final myDeviceId = ref.watch(myDeviceInfoProvider).valueOrNull?.deviceId;
    final displayNames = _displayNames();
    // 在线成员集合（本机始终算在线）
    final onlineIds = ref
            .watch(onlineDevicesProvider)
            .valueOrNull
            ?.map((d) => d.deviceId)
            .toSet() ??
        {};

    return [
      Text(
        context.trp('groupMembersCount', {'count': '${members.length}'}),
        style: TextStyle(
          fontSize: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 12),
      // 用 Wrap 而不是 GridView：按内容自适应高度，
      // GridView 固定宽高比会在格子内留白（或少行时大片空白）
      Wrap(
        spacing: 8,
        runSpacing: 12,
        children: [
          for (final member in members)
            _buildMemberCell(
              groupId,
              member,
              isOwner: isOwner,
              myDeviceId: myDeviceId,
              isOnline: member.deviceId == myDeviceId ||
                  onlineIds.contains(member.deviceId),
              displayName:
                  displayNames[member.deviceId]?.isNotEmpty == true
                      ? displayNames[member.deviceId]!
                      : context.tr('user'),
            ),
          _buildActionCell(
            icon: Icons.add,
            label: context.tr('add'),
            onTap: () {
              if (!isOwner) {
                showAppSnackBar(
                  context,
                  context.tr('onlyOwnerCanAdd'),
                  type: AppToastType.error,
                );
                return;
              }
              showAddMembersDialog(
                context,
                groupId: groupId,
                existingMemberIds:
                    members.map((m) => m.deviceId).toSet(),
              );
            },
          ),
          if (isOwner)
            _buildActionCell(
              icon: Icons.remove,
              label: context.tr('remove'),
              active: _kickMode,
              onTap: () => setState(() => _kickMode = !_kickMode),
            ),
        ],
      ),
      const SizedBox(height: 20),
      const Divider(height: 1),
      const SizedBox(height: 16),
      _buildGroupNameRow(group, isOwner),
      const SizedBox(height: 16),
      const Divider(height: 1),
      const SizedBox(height: 16),
    ];
  }

  /// 成员宫格单元：移出模式下非群主成员带红色减号角标，点击确认移出；
  /// 在线成员头像右下角带绿点
  Widget _buildMemberCell(
    String groupId,
    GroupMember member, {
    required bool isOwner,
    required String? myDeviceId,
    required bool isOnline,
    required String displayName,
  }) {
    final isSelf = member.deviceId == myDeviceId;
    final removable = _kickMode && isOwner && !isSelf && member.role != 'owner';

    return GestureDetector(
      onTap: removable
          ? () => _confirmKickMember(groupId, member.deviceId, displayName)
          : null,
      child: SizedBox(
        width: 64,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                DeviceAvatar(
                  name: displayName,
                  deviceId: member.deviceId,
                  radius: 22,
                  showOnlineDot: true,
                  isOnline: isOnline,
                ),
                if (removable)
                  Positioned(
                    right: -4,
                    top: -4,
                    child: Container(
                      width: 16,
                      height: 16,
                      decoration: const BoxDecoration(
                        color: Colors.red,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.remove,
                          size: 12, color: Colors.white),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              isSelf ? '$displayName${context.tr('meTag')}' : displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  /// 宫格里的操作单元（+ 添加 / − 移出）
  Widget _buildActionCell({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
  }) {
    final colors = context.colors;
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 64,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: active ? colors.accent : colors.hairline,
                ),
                color: active
                    ? colors.accent.withValues(alpha: 0.12)
                    : Colors.transparent,
              ),
              child: Icon(icon, size: 22, color: colors.iconSecondary),
            ),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(fontSize: 11)),
          ],
        ),
      ),
    );
  }

  /// 群聊名称行：群名靠右显示；群主点整行直接弹出改名界面（无编辑图标）
  Widget _buildGroupNameRow(Group? group, bool isOwner) {
    final colors = context.colors;
    return InkWell(
      onTap: isOwner && group != null ? () => _showRenameDialog(group) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Text(
              context.tr('groupName'),
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            // Expanded 让文本框占满剩余宽度，右对齐才能生效
            //（Flexible 松散只占自然宽，textAlign.right 看不到效果）
            Expanded(
              child: Text(
                group?.name ?? '',
                textAlign: TextAlign.right,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: colors.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showRenameDialog(Group group) {
    final controller = TextEditingController(text: group.name);
    showDialog(
      context: context,
      builder: (dialogContext) {
        Future<void> save() async {
          final trimmed = controller.text.trim();
          Navigator.pop(dialogContext);
          if (trimmed.isEmpty || trimmed == group.name) return;
          await ref
              .read(groupServiceProvider)
              .renameGroup(group.groupId, trimmed);
          if (mounted) {
            showAppSnackBar(
              context,
              context.tr('groupNameUpdated'),
              type: AppToastType.success,
            );
          }
        }

        return AlertDialog(
          title: Text(context.tr('editGroupName')),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(hintText: context.tr('inputGroupName')),
            // 回车 = 点保存
            onSubmitted: (_) => save(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.tr('cancel')),
            ),
            TextButton(
              onPressed: save,
              child: Text(context.tr('save')),
            ),
          ],
        );
      },
    );
  }

  Future<void> _confirmKickMember(
    String groupId,
    String deviceId,
    String displayName,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('kickMember')),
        content: Text(context.trp('confirmKick', {'name': displayName})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('remove'), style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(groupServiceProvider).kickMember(groupId, deviceId);
    }
  }

  /// 成员昵称实时解析：走共享 displayNamesProvider，不重复构建
  Map<String, String> _displayNames() {
    return ref.watch(displayNamesProvider);
  }

  // ---------------------------------------------------------------------------
  // 公共设置项：置顶/免打扰/清空/导出/删除（群成员另有退出群聊）
  // ---------------------------------------------------------------------------

  List<Widget> _buildCommonSections() {
    final conversation =
        ref.watch(conversationProvider(widget.conversationId)).valueOrNull;
    final mutedSet = ref.watch(mutedConversationsProvider).valueOrNull ?? {};
    if (conversation == null) return [];

    final isMuted = mutedSet.contains(conversation.id);
    final group = _isGroup
        ? ref.watch(groupProvider(_groupId)).valueOrNull
        : null;
    final isOwner = _isGroup && ref.watch(isGroupOwnerProvider(_groupId));

    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(context.tr('pinChat'), style: const TextStyle(fontSize: 14)),
        trailing: SmallSwitch(
          value: conversation.isPinned,
          onChanged: (value) => ref
              .read(chatServiceProvider)
              .pinConversation(conversation.id, value),
        ),
        onTap: () => ref
            .read(chatServiceProvider)
            .pinConversation(conversation.id, !conversation.isPinned),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(context.tr('muteNotifications'), style: const TextStyle(fontSize: 14)),
        trailing: SmallSwitch(
          value: isMuted,
          onChanged: (value) => ref
              .read(chatServiceProvider)
              .setConversationMuted(conversation.id, value),
        ),
        onTap: () => ref
            .read(chatServiceProvider)
            .setConversationMuted(conversation.id, !isMuted),
      ),
      const Divider(height: 20),
      // 高危操作区：独立浅红底色分区，与普通设置项视觉隔离；
      // 各操作按钮之间用细分割线隔开
      Builder(
        builder: (context) {
          final actions = <Widget>[
            _buildActionRow(
              icon: Icons.cleaning_services,
              label: context.tr('clearChatHistory'),
              onTap: () => ref
                  .read(chatServiceProvider)
                  .clearConversationMessages(conversation.id),
            ),
            if (_isGroup && !isOwner && group != null)
              _buildActionRow(
                icon: Icons.exit_to_app,
                label: context.tr('leaveGroup'),
                danger: true,
                onTap: () => _confirmLeaveGroup(group.groupId),
              ),
            _buildActionRow(
              icon: Icons.delete,
              label: context.tr('deleteConversation'),
              danger: true,
              onTap: () => showDeleteConversationDialog(
                context,
                ref,
                conversation,
                onDeleted: widget.onDeleted,
              ),
            ),
          ];
          return Container(
            decoration: BoxDecoration(
              color: Colors.red.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(10),
            ),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              children: [
                for (var i = 0; i < actions.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: 12,
                      endIndent: 12,
                      color: Colors.red.withValues(alpha: 0.15),
                    ),
                  actions[i],
                ],
              ],
            ),
          );
        },
      ),
    ];
  }

  Widget _buildActionRow({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool danger = false,
  }) {
    final color = danger ? Colors.red : context.colors.textPrimary;
    // 底部操作按钮居中显示
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 10),
            Text(label, style: TextStyle(fontSize: 14, color: color)),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmLeaveGroup(String groupId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('leaveGroup')),
        content: Text(context.tr('leaveGroupConfirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('leave'), style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(groupServiceProvider).leaveGroup(groupId);
      widget.onDeleted?.call();
    }
  }
}
