import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/online_device.dart';
import '../../l10n/app_strings.dart';
import '../../providers/chat_providers.dart';
import '../../services/database.dart';
import '../../utils/conversation_preview.dart';
import 'device_avatar.dart';
import 'group_avatar.dart';

/// 转发目标选择器
///
/// 显示在线设备和已有会话，供用户选择转发目标。
class ForwardTargetPicker extends ConsumerWidget {
  const ForwardTargetPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conversationsAsync = ref.watch(conversationsProvider);
    final devicesAsync = ref.watch(onlineDevicesProvider);
    // 黑名单设备/会话不作为转发目标（只能去黑名单列表找到）
    final blockedIds = ref.watch(blockedDevicesProvider).valueOrNull ?? {};

    return AlertDialog(
      title: Text(context.tr('forwardTo')),
      content: SizedBox(
        width: 320,
        height: 400,
        child: Column(
          children: [
            Expanded(
              child: devicesAsync.when(
                data: (devices) => _buildDevicesList(
                  context,
                  devices
                      .where((d) => !blockedIds.contains(d.deviceId))
                      .toList(),
                ),
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(
                  child: Text(context.trp('loadFailed', {'error': '$e'})),
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: conversationsAsync.when(
                data: (conversations) => _buildConversationsList(
                  context,
                  conversations
                      .where((c) =>
                          c.id.startsWith('group:') ||
                          !blockedIds.contains(c.id))
                      .toList(),
                ),
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(
                  child: Text(context.trp('loadFailed', {'error': '$e'})),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('cancel')),
        ),
      ],
    );
  }

  Widget _buildDevicesList(BuildContext context, List<OnlineDevice> devices) {
    if (devices.isEmpty) {
      return Center(child: Text(context.tr('noOnlineDevices')));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(8.0),
          child: Text(context.tr('onlineDevicesTitle'),
              style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: devices.length,
            itemBuilder: (context, index) {
              final device = devices[index];
              return ListTile(
                dense: true,
                leading: DeviceAvatar(
                  name: device.displayName.isNotEmpty
                      ? device.displayName
                      : context.tr('user'),
                  deviceId: device.deviceId,
                  radius: 16,
                ),
                title: Text(device.displayName.isNotEmpty
                    ? device.displayName
                    : context.tr('user')),
                // 副标题显示设备名（与设备列表一致，旧端无设备名回退在线）
                subtitle: Text(
                  device.deviceName?.isNotEmpty == true
                      ? device.deviceName!
                      : context.tr('online'),
                ),
                onTap: () => Navigator.pop(context, device.deviceId),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildConversationsList(BuildContext context, List<Conversation> conversations) {
    if (conversations.isEmpty) {
      return Center(child: Text(context.tr('noConversationsYet')));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(8.0),
          child: Text(context.tr('recentConversations'),
              style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: conversations.length,
            itemBuilder: (context, index) {
              final conversation = conversations[index];
              final name = conversation.displayName?.isNotEmpty == true
                  ? conversation.displayName!
                  : context.tr('user');
              return ListTile(
                dense: true,
                leading: conversation.id.startsWith('group:')
                    ? GroupAvatar(
                        groupId: conversation.id.substring(6),
                        size: 32,
                      )
                    : DeviceAvatar(
                        name: name,
                        deviceId: conversation.id,
                        radius: 16,
                      ),
                title: Text(name),
                subtitle: Text(
                  conversationPreviewText(context, conversation.lastMessagePreview),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.pop(context, conversation.id),
              );
            },
          ),
        ),
      ],
    );
  }
}
