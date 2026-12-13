import 'package:drift/drift.dart' as drift show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../l10n/app_strings.dart';
import '../../providers/chat_providers.dart';
import '../../services/database.dart';

/// 新建设备分组对话框：输入名称 → 落库（sortOrder = max+1）。
/// 返回新分组的 groupId，取消返回 null。
Future<String?> showNewDeviceGroupDialog(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => Consumer(
      builder: (context, ref, _) {
        final controller = TextEditingController();
        return AlertDialog(
          title: Text(context.tr('newDeviceGroup')),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              hintText: context.tr('inputDeviceGroupName'),
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => _create(context, ref, controller),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.tr('cancel')),
            ),
            FilledButton(
              onPressed: () => _create(context, ref, controller),
              child: Text(context.tr('create')),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> _create(
  BuildContext context,
  WidgetRef ref,
  TextEditingController controller,
) async {
  final name = controller.text.trim();
  if (name.isEmpty) return;
  final db = ref.read(dbProvider);
  final groups = ref.read(deviceGroupsProvider).valueOrNull ?? [];
  final maxOrder =
      groups.fold<int>(0, (max, g) => g.sortOrder > max ? g.sortOrder : max);
  final groupId = const Uuid().v4();
  await db.upsertDeviceGroup(DeviceGroupsCompanion(
    groupId: drift.Value(groupId),
    name: drift.Value(name),
    sortOrder: drift.Value(maxOrder + 1),
    createdAt: drift.Value(DateTime.now().millisecondsSinceEpoch),
  ));
  if (context.mounted) Navigator.pop(context, groupId);
}

/// 设备分组选择器：未分组 + 全部分组 + 底部"新建分组"项。
/// 返回选中的 groupId（空字符串 = 未分组），取消返回 null。
Future<String?> showDeviceGroupPicker(
  BuildContext context, {
  String? currentGroupId,
}) {
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => Consumer(
      builder: (context, ref, _) {
        final groups = ref.watch(deviceGroupsProvider).valueOrNull ?? [];
        return SimpleDialog(
          title: Text(context.tr('moveToGroup')),
          children: [
            _pickerTile(
              context,
              label: context.tr('ungrouped'),
              selected: currentGroupId == null,
              onTap: () => Navigator.pop(dialogContext, ''),
            ),
            for (final group in groups)
              _pickerTile(
                context,
                label: group.name,
                selected: currentGroupId == group.groupId,
                onTap: () => Navigator.pop(dialogContext, group.groupId),
              ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.create_new_folder_outlined),
              title: Text(context.tr('newDeviceGroup')),
              onTap: () async {
                final newId = await showNewDeviceGroupDialog(dialogContext);
                if (newId != null && dialogContext.mounted) {
                  Navigator.pop(dialogContext, newId);
                }
              },
            ),
          ],
        );
      },
    ),
  );
}

Widget _pickerTile(
  BuildContext context, {
  required String label,
  required bool selected,
  required VoidCallback onTap,
}) {
  return ListTile(
    title: Text(label),
    trailing: selected ? const Icon(Icons.check) : null,
    onTap: onTap,
  );
}
