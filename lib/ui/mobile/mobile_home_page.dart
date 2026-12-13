import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../services/notification_service.dart';
import '../widgets/nickname_setup_dialog.dart';
import '../widgets/eula_dialog.dart';
import 'chat_page.dart';
import 'conversations_page.dart';
import 'devices_page.dart';
import 'my_page.dart';

/// 移动端主页面，底部 Tab 导航
class MobileHomePage extends ConsumerStatefulWidget {
  const MobileHomePage({super.key});

  @override
  ConsumerState<MobileHomePage> createState() => _MobileHomePageState();
}

class _MobileHomePageState extends ConsumerState<MobileHomePage> {
  int _selectedIndex = 0;
  StreamSubscription<String>? _notificationSub;

  @override
  void initState() {
    super.initState();
    _notificationSub = NotificationService().notificationTapStream.listen(_onNotificationTap);
    _bootstrap();
  }

  /// 启动流程：先检查 EULA（App Store 1.2 合规）。未同意时先弹不可跳过的
  /// EULA 弹窗，同意后才触发 ChatService / GroupService 初始化——这样系统
  /// 权限弹窗（通知/本地网络）和任何网络行为都发生在用户同意协议之后。
  Future<void> _bootstrap() async {
    final eulaAccepted =
        await ref.read(chatServiceProvider).settingsService.getEulaAccepted();
    if (!mounted) return;
    if (!eulaAccepted) {
      await showEulaDialog(context, ref);
      if (!mounted) return;
    }
    // EULA 已同意：现在才启动服务并初始化
    ref.read(chatServiceInitProvider);
    ref.read(groupServiceInitProvider);
    await ref.read(chatServiceInitProvider.future);
    if (!mounted) return;
    final hasName = await ref.read(chatServiceProvider).hasCustomDisplayName();
    if (!hasName && mounted) {
      await showNicknameSetupDialog(context, ref);
    }
  }

  @override
  void dispose() {
    _notificationSub?.cancel();
    super.dispose();
  }

  void _onNotificationTap(String conversationId) {
    if (!mounted) return;
    // 避免回到前台时把上一个停留的会话误标记为已读
    ref.read(chatServiceProvider).setCurrentConversationId(conversationId);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatPage(conversationId: conversationId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final initAsync = ref.watch(chatServiceInitProvider);
    // 消息 Tab 角标：所有会话的未读数之和
    final totalUnread = ref.watch(conversationsProvider).valueOrNull?.fold<int>(
          0,
          (sum, c) => sum + c.unreadCount,
        ) ??
        0;

    return Scaffold(
      body: initAsync.when(
        data: (_) => IndexedStack(
          index: _selectedIndex,
          children: const [
            ConversationsPage(),
            DevicesPage(),
            MyPage(),
          ],
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => Center(child: Text(context.trp('initFailed', {'error': '$err'}))),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) => setState(() => _selectedIndex = index),
        destinations: [
          NavigationDestination(
            icon: Badge(
              isLabelVisible: totalUnread > 0,
              label: Text(totalUnread > 99 ? '99+' : '$totalUnread'),
              child: const Icon(Icons.message),
            ),
            label: context.tr('messages'),
          ),
          NavigationDestination(icon: const Icon(Icons.devices), label: context.tr('devices')),
          NavigationDestination(icon: const Icon(Icons.person), label: context.tr('my')),
        ],
      ),
    );
  }
}
