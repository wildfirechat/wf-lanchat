import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../widgets/chat_panel.dart';
import 'conversation_settings_page.dart';
import '../widgets/app_toast.dart';

/// 移动端聊天页
class ChatPage extends ConsumerWidget {
  final String conversationId;

  const ChatPage({super.key, required this.conversationId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conversationAsync = ref.watch(conversationProvider(conversationId));

    final title = conversationAsync.when(
      data: (c) {
        final displayName = c?.displayName?.isNotEmpty == true ? c!.displayName! : context.tr('user');
        return _buildTitle(context, ref, displayName);
      },
      loading: () => Text(context.tr('loading')),
      error: (_, __) => Text(context.tr('user')),
    );

    return Scaffold(
      appBar: AppBar(
        title: title,
        actions: [
          // 音视频通话入口，仅对方在线时可用
          if (ref.watch(onlineDevicesProvider).valueOrNull
                  ?.any((d) => d.deviceId == conversationId) ==
              true) ...[
            IconButton(
              icon: const Icon(Icons.call),
              tooltip: context.tr('voiceCall'),
              onPressed: () => _startCall(context, ref, true),
            ),
            IconButton(
              icon: const Icon(Icons.videocam),
              tooltip: context.tr('videoCall'),
              onPressed: () => _startCall(context, ref, false),
            ),
          ],
          // 会话设置页（与桌面端侧栏内容一致）
          IconButton(
            icon: const Icon(Icons.more_horiz),
            tooltip: context.tr('conversationSettings'),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => ConversationSettingsPage(
                  conversationId: conversationId,
                ),
              ),
            ),
          ),
        ],
      ),
      body: ChatPanel(conversationId: conversationId),
    );
  }

  Future<void> _startCall(
    BuildContext context,
    WidgetRef ref,
    bool audioOnly,
  ) async {
    await ref.read(callServiceInitProvider.future);
    final error = await ref
        .read(callServiceProvider)
        .startCall(conversationId, audioOnly: audioOnly);
    if (error != null && context.mounted) {
      showAppSnackBar(context, error, type: AppToastType.error);
    }
  }

  Widget _buildTitle(BuildContext context, WidgetRef ref, String displayName) {
    final devicesAsync = ref.watch(onlineDevicesProvider);
    final isTyping = ref.watch(typingProvider(conversationId));
    final isOnline = devicesAsync.when(
      data: (devices) => devices.any((d) => d.deviceId == conversationId),
      loading: () => false,
      error: (_, __) => false,
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            displayName,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: isOnline ? Colors.green : Colors.grey,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          isTyping ? context.tr('typing') : (isOnline ? context.tr('online') : context.tr('offline')),
          style: TextStyle(
            fontSize: 12,
            color: isTyping
                ? Theme.of(context).colorScheme.primary
                : (isOnline ? Colors.green : Colors.grey),
          ),
        ),
      ],
    );
  }
}
