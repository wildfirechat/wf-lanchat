import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/my_device_info.dart';
import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../services/cache_service.dart';
import '../../services/media_service.dart';
import '../widgets/device_avatar.dart';
import 'appearance_settings_page.dart';
import 'blocked_devices_page.dart';
import 'settings_pages.dart';
import '../widgets/app_toast.dart';

/// 我的页面
class MyPage extends ConsumerWidget {
  const MyPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final myInfoAsync = ref.watch(myDeviceInfoProvider);

    return Scaffold(
      appBar: AppBar(title: Text(context.tr('my'))),
      body: myInfoAsync.when(
        data: (info) => _buildContent(context, ref, info),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => Center(child: Text(context.trp('loadFailed', {'error': '$err'}))),
      ),
    );
  }

  Widget _buildContent(BuildContext context, WidgetRef ref, MyDeviceInfo info) {
    return ListView(
      children: [
        ListTile(
          // 点头像设置头像，点名称修改昵称
          leading: GestureDetector(
            onTap: () => _showAvatarSheet(context, ref),
            child: DeviceAvatar(
              name: info.displayName.isNotEmpty ? info.displayName : context.tr('user'),
              deviceId: info.deviceId,
              radius: 28,
              fontSize: 24,
            ),
          ),
          title: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => EditNamePage(initialName: info.displayName),
              ),
            ),
            child: Text(
              info.displayName.isNotEmpty ? info.displayName : context.tr('user'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
        ),
        const Divider(),
        // 菜单行字号统一 14（与外观与主题页一致），比 ListTile 默认 16 小一号
        ListTile(
          leading: const Icon(Icons.block, size: 22),
          title: Text(context.tr('blacklist'), style: const TextStyle(fontSize: 14)),
          trailing: const Icon(Icons.chevron_right, size: 18),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const BlockedDevicesPage()),
          ),
        ),
        const Divider(height: 1, indent: 56),
        ListTile(
          leading: const Icon(Icons.settings_outlined, size: 22),
          title: Text(context.tr('systemSettings'), style: const TextStyle(fontSize: 14)),
          trailing: const Icon(Icons.chevron_right, size: 18),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const SystemSettingsPage()),
          ),
        ),
        const Divider(height: 1, indent: 56),
        ListTile(
          leading: const Icon(Icons.palette_outlined, size: 22),
          title: Text(context.tr('appearance'), style: const TextStyle(fontSize: 14)),
          trailing: const Icon(Icons.chevron_right, size: 18),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AppearanceSettingsPage()),
          ),
        ),
        const Divider(height: 1, indent: 56),
        ListTile(
          leading: const Icon(Icons.cleaning_services, size: 22),
          title: Text(context.tr('clearCache'), style: const TextStyle(fontSize: 14)),
          onTap: () => _showClearCacheDialog(context, ref),
        ),
        const Divider(height: 1, indent: 56),
        ListTile(
          leading: const Icon(Icons.info, size: 22),
          title: Text(context.tr('about'), style: const TextStyle(fontSize: 14)),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AboutPage()),
          ),
        ),
      ],
    );
  }

  void _showSnackBar(
    BuildContext context,
    String message, {
    AppToastType type = AppToastType.info,
  }) {
    showAppSnackBar(context, message, type: type);
  }

  /// 设置头像底部弹层：更换（相册选图 → 压缩 256px 方形）/ 清除
  void _showAvatarSheet(BuildContext context, WidgetRef ref) {
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.image),
              title: Text(context.tr('changeAvatar')),
              onTap: () async {
                Navigator.pop(sheetContext);
                final mediaService = MediaService();
                final path = await mediaService.pickImageFromGallery();
                if (path == null) return;
                final compressed = await mediaService.compressAvatar(path);
                if (!context.mounted) return;
                if (compressed == null) {
                  _showSnackBar(context, context.tr('imageProcessFailed'), type: AppToastType.error);
                  return;
                }
                await ref.read(chatServiceProvider).setMyAvatar(compressed);
                if (context.mounted) _showSnackBar(context, context.tr('avatarUpdated'), type: AppToastType.success);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(context.tr('clearAvatar')),
              onTap: () async {
                Navigator.pop(sheetContext);
                await ref.read(chatServiceProvider).clearMyAvatar();
                if (context.mounted) _showSnackBar(context, context.tr('avatarCleared'), type: AppToastType.success);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showClearCacheDialog(BuildContext context, WidgetRef ref) {
    final cacheService = ref.read(cacheServiceProvider);

    showDialog(
      context: context,
      builder: (context) => FutureBuilder<int>(
        future: cacheService.getCacheSize(),
        builder: (context, snapshot) {
          final size = snapshot.data ?? 0;

          return AlertDialog(
            title: Text(context.tr('clearCache')),
            content: Text(
              snapshot.connectionState == ConnectionState.waiting
                  ? context.tr('computingCache')
                  : context.trp('cacheClearConfirm', {'size': CacheService.formatSize(size)}),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(context.tr('cancel')),
              ),
              TextButton(
                onPressed: snapshot.connectionState == ConnectionState.waiting
                    ? null
                    : () async {
                        Navigator.pop(context);
                        final freed = await cacheService.clearCache();
                        if (context.mounted) {
                          _showSnackBar(context, context.trp('cacheCleared', {'size': CacheService.formatSize(freed)}), type: AppToastType.success);
                        }
                      },
                child: Text(context.tr('confirm')),
              ),
            ],
          );
        },
      ),
    );
  }
}
