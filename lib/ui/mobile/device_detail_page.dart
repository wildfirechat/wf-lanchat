import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../widgets/device_detail_view.dart';
import 'chat_page.dart';
import '../widgets/app_toast.dart';

/// 设备详情页
///
/// 展示设备基本信息、在线状态，并提供「发送消息」入口。
/// 右上角菜单支持置顶、屏蔽、删除（仅离线）。
class DeviceDetailPage extends ConsumerWidget {
  final String deviceId;
  final String displayName;
  final bool isOnline;
  final String? ip;
  final int? port;

  const DeviceDetailPage({
    super.key,
    required this.deviceId,
    required this.displayName,
    required this.isOnline,
    this.ip,
    this.port,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conversationAsync = ref.watch(conversationProvider(deviceId));
    final blockedAsync = ref.watch(blockedDevicesProvider);
    final isPinned = conversationAsync.valueOrNull?.isPinned ?? false;
    final isBlocked = blockedAsync.valueOrNull?.contains(deviceId) ?? false;
    final service = ref.read(chatServiceProvider);
    // 当前备注（菜单对话框预填用）
    final remark = ref
        .watch(knownDevicesProvider)
        .valueOrNull
        ?.where((d) => d.id == deviceId)
        .firstOrNull
        ?.remark;

    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('deviceDetail')),
        // 备注/置顶/屏蔽/删除菜单放在标题栏（PC 端内嵌在详情视图右上角）。
        actions: [
          DeviceDetailMenuButton(
            isPinned: isPinned,
            isBlocked: isBlocked,
            isOnline: isOnline,
            onEditRemark: () =>
                showDeviceRemarkDialog(context, ref, deviceId, remark),
            onTogglePin: () async {
              await service.pinConversation(
                deviceId,
                !isPinned,
                displayName: displayName,
              );
            },
            onToggleBlock: () async {
              await service.setDeviceBlocked(deviceId, !isBlocked);
            },
            onDelete: isOnline ? null : () => _confirmDelete(context, ref),
          ),
        ],
      ),
      body: DeviceDetailView(
        deviceId: deviceId,
        displayName: displayName,
        isOnline: isOnline,
        isPinned: isPinned,
        isBlocked: isBlocked,
        ip: ip,
        port: port,
        showMenuButton: false,
        onSendMessage: () => _openChat(context),
      ),
    );
  }

  void _openChat(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatPage(conversationId: deviceId),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final name = displayName.isNotEmpty ? displayName : context.tr('user');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('deleteDevice')),
        content: Text(context.trp('confirmDeleteDevice', {'name': name})),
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

    if (confirmed == true) {
      final service = ref.read(chatServiceProvider);
      await service.deleteConversation(deviceId);
      await service.deleteKnownDevice(deviceId);
      if (context.mounted) {
        showAppSnackBar(
          context,
          context.tr('deleted'),
          type: AppToastType.success,
        );
        Navigator.pop(context);
      }
    }
  }
}
