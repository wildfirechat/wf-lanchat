import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import 'device_avatar.dart';
import 'device_group_picker.dart';

/// 设备详情视图（不含 Scaffold，可用于页面或内嵌面板）
class DeviceDetailView extends ConsumerWidget {
  final String deviceId;
  final String displayName;
  final bool isOnline;
  final bool isPinned;
  final bool isBlocked;
  final String? ip;
  final int? port;
  final VoidCallback? onSendMessage;
  final VoidCallback? onTogglePin;
  final VoidCallback? onToggleBlock;
  final VoidCallback? onDelete;

  /// 是否在视图右上角内嵌设置菜单按钮。
  /// 桌面端为 true；移动端为 false，菜单由 AppBar actions 承载。
  final bool showMenuButton;

  const DeviceDetailView({
    super.key,
    required this.deviceId,
    required this.displayName,
    required this.isOnline,
    this.isPinned = false,
    this.isBlocked = false,
    this.ip,
    this.port,
    this.onSendMessage,
    this.onTogglePin,
    this.onToggleBlock,
    this.onDelete,
    this.showMenuButton = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final onlineColor = Colors.green;
    final offlineColor = Colors.grey;
    final effectiveColor = isBlocked ? Colors.red : (isOnline ? onlineColor : offlineColor);

    // 会话统计（首次联系）与最后在线时间，均实时更新。
    final stats = ref.watch(conversationStatsProvider(deviceId)).valueOrNull;
    final firstMessageAt = stats?.$2;
    final knownDevice = ref
        .watch(knownDevicesProvider)
        .valueOrNull
        ?.where((d) => d.id == deviceId)
        .firstOrNull;
    final lastSeenAt = knownDevice?.lastSeenAt;
    final peerPlatform = knownDevice?.platform;
    final peerDeviceName = knownDevice?.deviceName;
    // 在线设备里携带的中转信息（来自 relay agent 的合成广播，见 OnlineDevice）
    final onlineDevice = ref
        .watch(onlineDevicesProvider)
        .valueOrNull
        ?.where((d) => d.deviceId == deviceId)
        .firstOrNull;
    final isRelayed = onlineDevice?.isRelayed ?? false;
    final relaySite = onlineDevice?.site;
    // 有备注时头部显示"备注名(原名)"，头像取备注首字
    final remark = knownDevice?.remark;
    final hasRemark = remark != null && remark.isNotEmpty;
    final originalName = knownDevice != null && knownDevice.displayName.isNotEmpty
        ? knownDevice.displayName
        : displayName;

    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerLowest,
      child: Stack(
        children: [
          // 详情内容包一层白色卡片：圆角 16 + 轻阴影分层
          Padding(
            padding: const EdgeInsets.all(16),
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 12,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                _buildHeader(
                  context,
                  effectiveColor,
                  shownName: hasRemark
                      ? '$remark($originalName)'
                      : (originalName.isNotEmpty
                          ? originalName
                          : context.tr('user')),
                  avatarName: hasRemark ? remark : originalName,
                ),
                const SizedBox(height: 16),
                // 信息区可滚动：全局字体放大（最大 145%）、长文本换行或
                // 横屏矮窗口导致内容超高时不溢出，底部按钮始终固定可见
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (peerDeviceName != null && peerDeviceName.isNotEmpty)
                          _buildInfoTile(
                            context,
                            icon: Icons.smartphone,
                            label: context.tr('deviceName'),
                            value: peerDeviceName,
                          ),
                        if (isOnline && ip != null && ip!.isNotEmpty)
                          _buildInfoTile(
                            context,
                            icon: Icons.network_wifi,
                            label: context.tr('ipAddress'),
                            value: port != null && port! > 0 ? '$ip:$port' : ip!,
                          ),
                        if (isRelayed)
                          _buildInfoTile(
                            context,
                            icon: Icons.hub_outlined,
                            label: context.tr('deviceSource'),
                            value: (relaySite != null && relaySite.isNotEmpty)
                                ? context.trp('relayViaSite', {'site': relaySite})
                                : context.tr('relayViaUnknown'),
                          ),
                        if (peerPlatform != null && peerPlatform.isNotEmpty)
                          _buildInfoTile(
                            context,
                            icon: Icons.devices_other,
                            label: context.tr('platform'),
                            value: peerPlatform,
                          ),
                        if (!isOnline && lastSeenAt != null)
                          _buildInfoTile(
                            context,
                            icon: Icons.access_time,
                            label: context.tr('lastSeen'),
                            value: _formatTimestamp(context, lastSeenAt),
                          ),
                        if (firstMessageAt != null)
                          _buildInfoTile(
                            context,
                            icon: Icons.history,
                            label: context.tr('firstContact'),
                            value: _formatTimestamp(context, firstMessageAt),
                          ),
                        _buildInfoTile(
                          context,
                          icon: Icons.folder_outlined,
                          label: context.tr('groupLabel'),
                          value: ref
                                  .watch(deviceGroupsProvider)
                                  .valueOrNull
                                  ?.where((g) => g.groupId == knownDevice?.groupId)
                                  .firstOrNull
                                  ?.name ??
                              context.tr('ungrouped'),
                          onTap: () => _pickGroup(context, ref, knownDevice?.groupId),
                        ),
                        _buildInfoTile(
                          context,
                          icon: Icons.verified_user_outlined,
                          label: context.tr('trustState'),
                          value: knownDevice?.publicKey != null ? context.tr('trustTrusted') : context.tr('trustNone'),
                        ),
                      ],
                    ),
                  ),
                ),
                if (isBlocked)
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: null,
                      icon: const Icon(Icons.block),
                      label: Text(context.tr('blocked')),
                    ),
                  )
                else if (onSendMessage != null)
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: onSendMessage,
                      icon: const Icon(Icons.message),
                      label: Text(context.tr('sendMessage')),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // 设置入口固定在右上角（备注/置顶/屏蔽/删除）；移动端放在 AppBar，不内嵌。
          if (showMenuButton)
            Positioned(
              top: 8,
              right: 8,
              child: DeviceDetailMenuButton(
                isPinned: isPinned,
                isBlocked: isBlocked,
                isOnline: isOnline,
                onEditRemark: () =>
                    showDeviceRemarkDialog(context, ref, deviceId, remark),
                onTogglePin: onTogglePin,
                onToggleBlock: onToggleBlock,
                onDelete: onDelete,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    Color statusColor, {
    required String shownName,
    required String avatarName,
  }) {
    return Center(
      child: Column(
        children: [
          DeviceAvatar(
            name: avatarName,
            deviceId: deviceId,
            radius: 48,
            fontSize: 36,
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  shownName,
                  // 备注+原名可能很长：最多两行，超出省略，避免撑爆头部
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (isPinned) ...[
                const SizedBox(width: 8),
                const Icon(Icons.push_pin, size: 20, color: Colors.orange),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                isBlocked ? context.tr('blocked') : (isOnline ? context.tr('online') : context.tr('offline')),
                style: TextStyle(
                  fontSize: 15,
                  color: statusColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInfoTile(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    VoidCallback? onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    value,
                    style: const TextStyle(fontSize: 15),
                  ),
                ],
              ),
            ),
            if (onTap != null)
              Icon(
                Icons.chevron_right,
                size: 18,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
          ],
        ),
      ),
    );
  }

  /// 选择设备分组：未分组 + 全部分组 + 新建分组，选择后落库
  Future<void> _pickGroup(
    BuildContext context,
    WidgetRef ref,
    String? currentGroupId,
  ) async {
    final selected =
        await showDeviceGroupPicker(context, currentGroupId: currentGroupId);
    if (selected == null) return;
    await ref
        .read(dbProvider)
        .setDeviceGroup(deviceId, selected.isEmpty ? null : selected);
  }

  /// 时间戳格式化：今天/昨天 + 时刻，更早显示完整日期。
  String _formatTimestamp(BuildContext context, int ts) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ts);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final time = DateFormat('HH:mm').format(dt);
    if (day == today) return context.trp('lastOnlineToday', {'time': time});
    if (day == today.subtract(const Duration(days: 1))) {
      return context.trp('lastOnlineYesterday', {'time': time});
    }
    return DateFormat('yyyy-MM-dd HH:mm').format(dt);
  }
}

/// 设备详情的设置菜单按钮（备注/置顶/屏蔽/删除，删除仅离线时显示）。
///
/// 桌面端内嵌在详情视图右上角；移动端放在设备详情页的 AppBar actions。
class DeviceDetailMenuButton extends StatelessWidget {
  final bool isPinned;
  final bool isBlocked;
  final bool isOnline;
  final VoidCallback? onEditRemark;
  final VoidCallback? onTogglePin;
  final VoidCallback? onToggleBlock;
  final VoidCallback? onDelete;

  const DeviceDetailMenuButton({
    super.key,
    this.isPinned = false,
    this.isBlocked = false,
    this.isOnline = false,
    this.onEditRemark,
    this.onTogglePin,
    this.onToggleBlock,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.settings),
      tooltip: context.tr('moreActions'),
      onSelected: (value) {
        switch (value) {
          case 'remark':
            onEditRemark?.call();
            break;
          case 'pin':
            onTogglePin?.call();
            break;
          case 'block':
            onToggleBlock?.call();
            break;
          case 'delete':
            onDelete?.call();
            break;
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: 'remark',
          child: Row(
            children: [
              const Icon(Icons.edit_note),
              const SizedBox(width: 8),
              Text(context.tr('remark')),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'pin',
          child: Row(
            children: [
              Icon(isPinned ? Icons.push_pin_outlined : Icons.push_pin),
              const SizedBox(width: 8),
              Text(isPinned ? context.tr('unpin') : context.tr('pin')),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'block',
          child: Row(
            children: [
              Icon(isBlocked ? Icons.notifications_active : Icons.block),
              const SizedBox(width: 8),
              Text(isBlocked ? context.tr('unblockDevice') : context.tr('block')),
            ],
          ),
        ),
        if (!isOnline)
          PopupMenuItem(
            value: 'delete',
            child: Row(
              children: [
                const Icon(Icons.delete, color: Colors.red),
                const SizedBox(width: 8),
                Text(context.tr('delete'), style: const TextStyle(color: Colors.red)),
              ],
            ),
          ),
      ],
    );
  }
}

/// 备注编辑对话框：预填当前备注，留空保存即清除备注（恢复显示对方昵称）。
/// 桌面/移动共用，由设备详情的设置菜单触发。
Future<void> showDeviceRemarkDialog(
  BuildContext context,
  WidgetRef ref,
  String deviceId,
  String? currentRemark,
) async {
  final controller = TextEditingController(text: currentRemark ?? '');
  final saved = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(dialogContext.tr('setRemark')),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(
          hintText: dialogContext.tr('remarkHint'),
          isDense: true,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (_) => Navigator.pop(dialogContext, true),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(dialogContext.tr('cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(dialogContext.tr('save')),
        ),
      ],
    ),
  );
  if (saved == true) {
    // 空备注合法：表示清除备注
    await ref.read(chatServiceProvider).setDeviceRemark(deviceId, controller.text);
  }
}
