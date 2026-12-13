import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_strings.dart';
import '../../providers/chat_providers.dart';
import 'call_actions.dart';
import 'device_avatar.dart';
import 'app_toast.dart';

/// 用户资料卡弹窗（PC 端，仿微信 PC 资料卡）：
/// 左上昵称/设备名/平台，右上头像；[showActions] 为 true 时底部带
/// 发送消息/音频通话/视频通话（群聊里点其他成员头像的场景）。
///
/// [position] 为点击的全局坐标，卡片在它附近弹出（边缘自动收拢）；
/// [onSendMessage] 由调用方处理会话跳转（桌面端选中单聊会话）。
Future<void> showUserProfileCard(
  BuildContext context, {
  required String deviceId,
  required Offset position,
  bool showActions = false,
  void Function(String deviceId)? onSendMessage,
}) {
  final screen = MediaQuery.of(context).size;
  const cardW = 300.0;
  // 卡片高度随内容变化，按带操作按钮的最大高度估算做下边缘收拢
  const cardMaxH = 320.0;
  final maxLeft = (screen.width - cardW - 8).clamp(8.0, double.infinity);
  final maxTop = (screen.height - cardMaxH - 8).clamp(8.0, double.infinity);
  final left = position.dx.clamp(8.0, maxLeft);
  final top = position.dy.clamp(8.0, maxTop);

  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'user-profile-card',
    // 透明遮罩：点卡片外任意位置关闭
    barrierColor: Colors.transparent,
    pageBuilder: (dialogContext, _, __) => Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          child: Material(
            elevation: 12,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            color: Theme.of(dialogContext).colorScheme.surface,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: cardW),
              child: UserProfileCard(
                deviceId: deviceId,
                showActions: showActions,
                onSendMessage: onSendMessage,
                parentContext: context,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// 资料卡内容（[showUserProfileCard] 使用，也方便内嵌）
class UserProfileCard extends ConsumerWidget {
  final String deviceId;
  final bool showActions;
  final void Function(String deviceId)? onSendMessage;

  /// 弹窗外层 context：关闭弹窗后弹 SnackBar / 跳通话页用
  final BuildContext parentContext;

  const UserProfileCard({
    super.key,
    required this.deviceId,
    required this.parentContext,
    this.showActions = false,
    this.onSendMessage,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final myInfo = ref.watch(myDeviceInfoProvider).valueOrNull;
    final isSelf = deviceId == myInfo?.deviceId;

    final String name;
    final String? deviceName;
    final String? platform;
    if (isSelf) {
      name = myInfo?.displayName.isNotEmpty == true
          ? myInfo!.displayName
          : context.tr('user');
      deviceName = myInfo?.deviceName;
      platform = myInfo?.platform;
    } else {
      final names = ref.watch(displayNamesProvider);
      name = names[deviceId]?.isNotEmpty == true
          ? names[deviceId]!
          : context.tr('user');
      final known = ref
          .watch(knownDevicesProvider)
          .valueOrNull
          ?.where((d) => d.id == deviceId)
          .firstOrNull;
      deviceName = known?.deviceName;
      platform = known?.platform;
    }

    final labelStyle = TextStyle(
      fontSize: 12,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (deviceName != null && deviceName.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('${context.tr('deviceName')}: $deviceName',
                          style: labelStyle),
                    ],
                    if (platform != null && platform.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text('${context.tr('platform')}: $platform',
                          style: labelStyle),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 16),
              DeviceAvatar(name: name, deviceId: deviceId, radius: 28),
            ],
          ),
          if (showActions && !isSelf) ...[
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _actionButton(
                  context,
                  ref,
                  icon: Icons.chat_bubble_outline,
                  label: context.tr('sendMessage'),
                  onTap: () {
                    Navigator.pop(context);
                    onSendMessage?.call(deviceId);
                  },
                ),
                _actionButton(
                  context,
                  ref,
                  icon: Icons.call,
                  label: context.tr('voiceCall'),
                  onTap: () => _startCall(context, ref, audioOnly: true),
                ),
                _actionButton(
                  context,
                  ref,
                  icon: Icons.videocam,
                  label: context.tr('videoCall'),
                  onTap: () => _startCall(context, ref, audioOnly: false),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _actionButton(
    BuildContext context,
    WidgetRef ref, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final color = Theme.of(context).colorScheme.primary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(fontSize: 12, color: color)),
          ],
        ),
      ),
    );
  }

  /// 发起通话（与聊天页顶栏通话入口同管线）；先关弹窗再跳通话页
  Future<void> _startCall(
    BuildContext context,
    WidgetRef ref, {
    required bool audioOnly,
  }) async {
    Navigator.pop(context);
    final error = await startCallEverywhere(
      ref,
      deviceId,
      audioOnly: audioOnly,
    );
    if (error != null && parentContext.mounted) {
      showAppSnackBar(
        parentContext,
        error,
        type: AppToastType.error,
      );
    }
  }
}
