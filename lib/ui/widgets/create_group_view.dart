import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../models/online_device.dart';
import '../../services/database.dart';
import 'device_avatar.dart';

/// 弹出"发起群聊"对话框（桌面端与移动端共用）：
/// 群名输入 + 在线设备多选 → createGroup，建群成功回调 [onCreated]。
/// 只勾选 1 人时不建群，回调 [onOpenSingleChat] 打开该用户的单聊。
Future<void> showCreateGroupDialog(
  BuildContext context, {
  required void Function(Group group) onCreated,
  required void Function(String deviceId) onOpenSingleChat,
  Set<String>? initialSelectedIds,
}) {
  return showDialog(
    context: context,
    builder: (dialogContext) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
        child: CreateGroupView(
          initialSelectedIds: initialSelectedIds,
          onCreated: (group) {
            Navigator.of(dialogContext).pop();
            onCreated(group);
          },
          onOpenSingleChat: (deviceId) {
            Navigator.of(dialogContext).pop();
            onOpenSingleChat(deviceId);
          },
        ),
      ),
    ),
  );
}

/// 建群表单内容（[showCreateGroupDialog] 使用）
class CreateGroupView extends ConsumerStatefulWidget {
  final void Function(Group group) onCreated;

  /// 只勾选 1 人时触发：不建群，打开该用户的单聊
  final void Function(String deviceId) onOpenSingleChat;

  /// 打开时已勾选的成员（从单聊会话设置发起建群时带上对方）
  final Set<String>? initialSelectedIds;

  const CreateGroupView({
    super.key,
    required this.onCreated,
    required this.onOpenSingleChat,
    this.initialSelectedIds,
  });

  @override
  ConsumerState<CreateGroupView> createState() => _CreateGroupViewState();
}

class _CreateGroupViewState extends ConsumerState<CreateGroupView> {
  final TextEditingController _nameController = TextEditingController();
  late final Set<String> _selectedIds = {...?widget.initialSelectedIds};
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    // 确保 GroupService 已初始化
    ref.read(groupServiceInitProvider);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onlineDevices = ref.watch(onlineDevicesProvider).valueOrNull ?? [];
    final myDeviceId = ref.watch(myDeviceInfoProvider).valueOrNull?.deviceId;
    // 黑名单设备不作为候选（只能去黑名单列表找到）
    final blockedIds = ref.watch(blockedDevicesProvider).valueOrNull ?? {};
    final onlineIds = onlineDevices.map((d) => d.deviceId).toSet();
    // 候选成员：除自己外的在线设备
    final candidates = onlineDevices
        .where((d) => d.deviceId != myDeviceId)
        .where((d) => !blockedIds.contains(d.deviceId))
        .toList();
    // 预选成员（从单聊会话设置发起建群时的对方）离线也显示，否则不可见、无法取消
    if (widget.initialSelectedIds != null) {
      final known = ref.watch(knownDevicesProvider).valueOrNull ?? [];
      for (final id in widget.initialSelectedIds!) {
        if (id == myDeviceId ||
            onlineIds.contains(id) ||
            blockedIds.contains(id)) {
          continue;
        }
        final k = known.where((d) => d.id == id).firstOrNull;
        if (k != null) {
          candidates.add(OnlineDevice(
            deviceId: k.id,
            displayName: k.effectiveName,
            ip: '',
            port: 0,
            deviceName: k.deviceName,
            lastSeenAt: DateTime.now(),
          ));
        }
      }
    }

    // 群名可留空（创建时用默认名"群组"），只需勾选成员
    final canCreate = _selectedIds.isNotEmpty && !_creating;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Row(
            children: [
              Text(
                context.tr('createGroup'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            controller: _nameController,
            decoration: InputDecoration(
              hintText: context.tr('groupNameHint'),
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
            // 回车 = 点创建（未满足创建条件时与按钮置灰一致，不响应）
            onSubmitted: (_) {
              if (canCreate) _createGroup();
            },
          ),
        ),
        const SizedBox(height: 8),
        Flexible(
          child: candidates.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(context.tr('noOnlineDevices')),
                  ),
                )
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (context, index) {
                    final device = candidates[index];
                    final name = device.displayName.isNotEmpty
                        ? device.displayName
                        : context.tr('user');
                    final selected = _selectedIds.contains(device.deviceId);
                    return CheckboxListTile(
                      value: selected,
                      onChanged: (checked) {
                        setState(() {
                          if (checked == true) {
                            _selectedIds.add(device.deviceId);
                          } else {
                            _selectedIds.remove(device.deviceId);
                          }
                        });
                      },
                      secondary:
                          DeviceAvatar(name: name, deviceId: device.deviceId),
                      title: Text(name, overflow: TextOverflow.ellipsis),
                      // 副标题显示设备名（无设备名时回退在线状态）
                      subtitle: Text(
                        device.deviceName?.isNotEmpty == true
                            ? device.deviceName!
                            : (onlineIds.contains(device.deviceId)
                                ? context.tr('online')
                                : context.tr('offline')),
                        style: const TextStyle(fontSize: 12),
                      ),
                      controlAffinity: ListTileControlAffinity.trailing,
                    );
                  },
                ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text(
                context.trp('selectedCount', {'count': '${_selectedIds.length}'}),
                style: TextStyle(fontSize: 12, color: Colors.grey[600]),
              ),
              const SizedBox(width: 12),
              FilledButton(
                onPressed: canCreate ? _createGroup : null,
                child: _creating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(context.tr('createGroup')),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _createGroup() async {
    if (_selectedIds.isEmpty) return;
    // 只选 1 人时不创建群组，直接打开该用户的单聊
    if (_selectedIds.length == 1) {
      widget.onOpenSingleChat(_selectedIds.first);
      return;
    }
    // 不输入群名也可以创建：用默认群名"群组"
    final input = _nameController.text.trim();
    final name = input.isEmpty ? context.tr('defaultGroupName') : input;
    setState(() => _creating = true);
    try {
      final group = await ref
          .read(groupServiceProvider)
          .createGroup(name, _selectedIds.toList());
      widget.onCreated(group);
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }
}
