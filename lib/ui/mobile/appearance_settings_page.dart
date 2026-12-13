import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_strings.dart';
import '../../providers/chat_providers.dart';
import '../../services/settings_service.dart';
import '../../theme/app_colors.dart';

/// 移动端外观与主题设置页：界面语言 / 主题 / 字体大小。
/// 与桌面端"外观与主题"共用同一套 provider（语言、字号、主题全局生效）。
class AppearanceSettingsPage extends ConsumerWidget {
  const AppearanceSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final localeMode = ref.watch(localeProvider);
    final fontScale = ref.watch(fontScaleProvider);
    final themeMode =
        ref.watch(themeModeProvider).valueOrNull ?? ThemeMode.system;

    final localeLabel = localeMode == 'follow_system'
        ? context.tr('followSystem')
        : languageNativeName(localeMode);
    final themeLabel = switch (themeMode) {
      ThemeMode.light => context.tr('light'),
      ThemeMode.dark => context.tr('dark'),
      _ => context.tr('followSystem'),
    };
    final currentIndex = SettingsService.fontScaleFactors
        .indexOf(fontScale)
        .clamp(0, SettingsService.fontScaleFactors.length - 1);

    return Scaffold(
      appBar: AppBar(title: Text(context.tr('appearance'))),
      body: ListView(
        children: [
          _buildRow(
            context,
            title: context.tr('language'),
            value: localeLabel,
            onTap: () => _showLanguageDialog(context, ref),
          ),
          const Divider(height: 1, indent: 16),
          _buildRow(
            context,
            title: context.tr('theme'),
            value: themeLabel,
            onTap: () => _showThemeDialog(context, ref),
          ),
          const Divider(height: 1, indent: 16),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.tr('fontSize'),
                    style: const TextStyle(fontSize: 14)),
                const SizedBox(height: 8),
                Text(context.tr('fontPreview'),
                    style: const TextStyle(fontSize: 16)),
                Text(
                  context.trp('fontScaleHint',
                      {'percent': '${(fontScale * 100).round()}'}),
                  style:
                      TextStyle(fontSize: 13, color: colors.textSecondary),
                ),
                Slider(
                  value: currentIndex.toDouble(),
                  min: 0,
                  max: SettingsService.fontScaleFactors.length - 1,
                  divisions: SettingsService.fontScaleFactors.length - 1,
                  label: '${(fontScale * 100).round()}%',
                  onChanged: (v) =>
                      ref.read(fontScaleProvider.notifier).setIndex(v.round()),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final f in SettingsService.fontScaleFactors)
                      Text(
                        '${(f * 100).round()}%',
                        style: TextStyle(
                            fontSize: 10, color: colors.textTertiary),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRow(
    BuildContext context, {
    required String title,
    required String value,
    required VoidCallback onTap,
  }) {
    final colors = context.colors;
    return ListTile(
      title: Text(title, style: const TextStyle(fontSize: 14)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value,
              style: TextStyle(fontSize: 13, color: colors.textSecondary)),
          Icon(Icons.chevron_right, size: 18, color: colors.textTertiary),
        ],
      ),
      onTap: onTap,
    );
  }

  /// 界面语言选择（跟随系统 + kAppLanguages 全列表，语言名用各自母语展示）
  void _showLanguageDialog(BuildContext context, WidgetRef ref) {
    final current = ref.read(localeProvider);
    showDialog(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(context.tr('language')),
        children: [
          ListTile(
            title: Text(context.tr('followSystem')),
            trailing: current == 'follow_system' ? const Icon(Icons.check) : null,
            onTap: () {
              ref.read(localeProvider.notifier).setMode('follow_system');
              Navigator.pop(dialogContext);
            },
          ),
          for (final lang in kAppLanguages)
            ListTile(
              title: Text(lang.nativeName),
              trailing: current == lang.tag ? const Icon(Icons.check) : null,
              onTap: () {
                ref.read(localeProvider.notifier).setMode(lang.tag);
                Navigator.pop(dialogContext);
              },
            ),
        ],
      ),
    );
  }

  /// 主题三选一（跟随系统 / 浅色 / 深色）
  void _showThemeDialog(BuildContext context, WidgetRef ref) {
    final current = ref.read(themeModeProvider).valueOrNull ?? ThemeMode.system;
    showDialog(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(context.tr('theme')),
        children: [
          for (final (mode, label) in [
            (ThemeMode.system, context.tr('followSystem')),
            (ThemeMode.light, context.tr('light')),
            (ThemeMode.dark, context.tr('dark')),
          ])
            ListTile(
              title: Text(label),
              trailing: current == mode ? const Icon(Icons.check) : null,
              onTap: () async {
                await ref
                    .read(chatServiceProvider)
                    .settingsService
                    .setThemeMode(mode);
                ref.invalidate(themeModeProvider);
                if (dialogContext.mounted) Navigator.pop(dialogContext);
              },
            ),
        ],
      ),
    );
  }
}
