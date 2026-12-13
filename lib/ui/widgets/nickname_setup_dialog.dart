import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_strings.dart';
import '../../providers/chat_providers.dart';

/// 首次启动引导设置昵称：本机还没有显式昵称时弹出。
/// 输入框预填当前展示名（未自定义时回退为设备名）。
/// 点保存、或任意方式关闭弹窗（点外部/返回键）都会把当前值落库——
/// 即"跳过 = 使用当前名称"，弹窗只出现一次，下次启动不再弹出。
Future<void> showNicknameSetupDialog(BuildContext context, WidgetRef ref) async {
  final chatService = ref.read(chatServiceProvider);
  final currentName = chatService.myDeviceInfo.displayName.trim();
  final controller = TextEditingController(text: currentName);

  /// 落库昵称：输入为空时回退为当前展示名（设备名）。
  Future<void> save(String raw) async {
    final name = raw.isNotEmpty ? raw : currentName;
    if (name.isEmpty) return;
    await chatService.setDisplayName(name);
    ref.invalidate(myDeviceInfoProvider);
  }

  await showDialog(
    context: context,
    builder: (dialogContext) {
      void saveAndClose() {
        final name = controller.text.trim();
        Navigator.pop(dialogContext);
        save(name);
      }

      return AlertDialog(
        title: Text(dialogContext.tr('nicknameSetupTitle')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 24,
          decoration: InputDecoration(
            hintText: dialogContext.tr('nicknameSetupHint'),
          ),
          // 回车 = 点保存
          onSubmitted: (_) => saveAndClose(),
        ),
        actions: [
          FilledButton(
            onPressed: saveAndClose,
            child: Text(dialogContext.tr('save')),
          ),
        ],
      );
    },
  );

  // 点弹窗外部 / 返回键关闭时也视为接受当前名称：若昵称仍未落库则保存。
  if (!await chatService.hasCustomDisplayName()) {
    await save(controller.text.trim());
  }
  controller.dispose();
}
