import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../widgets/group_chat_panel.dart';
import 'conversation_settings_page.dart';

/// 移动端群聊页
class GroupChatPage extends ConsumerWidget {
  final String groupId;

  const GroupChatPage({super.key, required this.groupId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final group = ref.watch(groupProvider(groupId)).valueOrNull;
    final members = ref.watch(groupMembersProvider(groupId)).valueOrNull ?? [];
    final onlineIds = ref
            .watch(onlineDevicesProvider)
            .valueOrNull
            ?.map((d) => d.deviceId)
            .toSet() ??
        {};
    final myDeviceId = ref.watch(myDeviceInfoProvider).valueOrNull?.deviceId;
    // 在线人数：本机始终算在线，其余成员按在线设备表匹配
    final onlineCount = members
        .where((m) => m.deviceId == myDeviceId || onlineIds.contains(m.deviceId))
        .length;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          '${group?.name ?? context.tr('group')}($onlineCount/${members.length})',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          // 会话设置页（与桌面端侧栏内容一致）
          IconButton(
            icon: const Icon(Icons.more_horiz),
            tooltip: context.tr('conversationSettings'),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ConversationSettingsPage(
                    conversationId: 'group:$groupId',
                  ),
                ),
              );
            },
          ),
        ],
      ),
      // 群主离线禁发由 panel 内处理
      body: GroupChatPanel(groupId: groupId),
    );
  }
}
