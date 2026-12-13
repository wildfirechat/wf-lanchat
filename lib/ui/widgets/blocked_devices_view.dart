import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../services/database.dart';
import 'device_avatar.dart';

/// 黑名单（被屏蔽设备）列表，双端共用。
///
/// 被屏蔽设备的帧在传输层直接丢弃、聊天页禁止发送。
/// 这里提供统一入口查看并移出黑名单（解除屏蔽）。
class BlockedDevicesView extends ConsumerWidget {
  const BlockedDevicesView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final blockedIds = ref.watch(blockedDevicesProvider).valueOrNull ?? {};
    final known = ref.watch(knownDevicesProvider).valueOrNull ?? [];
    final online = ref.watch(onlineDevicesProvider).valueOrNull ?? [];

    final names = {
      for (final d in online) d.deviceId: d.displayName,
      for (final d in known) d.id: d.effectiveName,
    };
    final onlineIds = online.map((d) => d.deviceId).toSet();

    if (blockedIds.isEmpty) {
      return Center(child: Text(context.tr('blacklistEmpty')));
    }

    final ids = blockedIds.toList();
    return ListView.separated(
      itemCount: ids.length,
      separatorBuilder: (context, index) => const Divider(height: 1, indent: 72),
      itemBuilder: (context, index) {
        final deviceId = ids[index];
        final name = names[deviceId]?.isNotEmpty == true
            ? names[deviceId]!
            : context.tr('user');
        final isOnline = onlineIds.contains(deviceId);
        return ListTile(
          leading: DeviceAvatar(name: name, deviceId: deviceId),
          title: Text(name, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            isOnline ? context.tr('online') : context.tr('offline'),
            style: TextStyle(
              fontSize: 12,
              color: isOnline ? Colors.green : Colors.grey,
            ),
          ),
          trailing: TextButton(
            onPressed: () => _confirmUnblock(context, ref, deviceId, name),
            child: Text(context.tr('unblock')),
          ),
        );
      },
    );
  }

  Future<void> _confirmUnblock(
    BuildContext context,
    WidgetRef ref,
    String deviceId,
    String displayName,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('unblock')),
        content: Text(context.trp('unblockConfirm', {'name': displayName})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('remove')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(chatServiceProvider).setDeviceBlocked(deviceId, false);
    }
  }
}
