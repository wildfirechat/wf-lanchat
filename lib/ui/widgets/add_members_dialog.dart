import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../services/database.dart';
import 'device_avatar.dart';

/// 添加群成员对话框（桌面端会话设置侧栏、移动端会话设置页共用）。
/// 多选在线/已知设备（排除已在群成员），确认后 addMembers。
void showAddMembersDialog(
  BuildContext context, {
  required String groupId,
  required Set<String> existingMemberIds,
}) {
  showDialog(
    context: context,
    builder: (dialogContext) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
        child: _AddMembersView(
          groupId: groupId,
          existingMemberIds: existingMemberIds,
          onDone: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    ),
  );
}

/// 添加成员的多选列表（对话框内容）
class _AddMembersView extends ConsumerStatefulWidget {
  final String groupId;
  final Set<String> existingMemberIds;
  final VoidCallback onDone;

  const _AddMembersView({
    required this.groupId,
    required this.existingMemberIds,
    required this.onDone,
  });

  @override
  ConsumerState<_AddMembersView> createState() => _AddMembersViewState();
}

class _AddMembersViewState extends ConsumerState<_AddMembersView> {
  final Set<String> _selectedIds = {};
  bool _adding = false;

  @override
  Widget build(BuildContext context) {
    final myDeviceId = ref.watch(myDeviceInfoProvider).valueOrNull?.deviceId;
    final onlineDevices = ref.watch(onlineDevicesProvider).valueOrNull ?? [];
    final knownDevices = ref.watch(knownDevicesProvider).valueOrNull ?? [];
    // 黑名单设备不作为候选（只能去黑名单列表找到）
    final blockedIds = ref.watch(blockedDevicesProvider).valueOrNull ?? {};

    // 候选：在线 + 已知设备，排除自己和已在群成员；在线的排前面
    // 本地备注优先于对方昵称
    final remarkById = {
      for (final d in knownDevices)
        if (d.remark != null && d.remark!.isNotEmpty) d.id: d.remark!,
    };
    final onlineIds = onlineDevices.map((d) => d.deviceId).toSet();
    final candidates = <_AddMemberCandidate>[];
    final seen = <String>{};
    for (final d in onlineDevices) {
      if (d.deviceId == myDeviceId ||
          widget.existingMemberIds.contains(d.deviceId) ||
          blockedIds.contains(d.deviceId)) {
        continue;
      }
      seen.add(d.deviceId);
      final remark = remarkById[d.deviceId];
      candidates.add(_AddMemberCandidate(
        deviceId: d.deviceId,
        displayName: remark != null && remark.isNotEmpty
            ? remark
            : (d.displayName.isNotEmpty ? d.displayName : context.tr('user')),
        isOnline: true,
        deviceName: d.deviceName,
      ));
    }
    for (final d in knownDevices) {
      if (seen.contains(d.id) ||
          d.id == myDeviceId ||
          widget.existingMemberIds.contains(d.id) ||
          blockedIds.contains(d.id)) {
        continue;
      }
      candidates.add(_AddMemberCandidate(
        deviceId: d.id,
        displayName: d.effectiveName.isNotEmpty ? d.effectiveName : context.tr('user'),
        isOnline: onlineIds.contains(d.id),
        deviceName: d.deviceName,
      ));
    }

    final canAdd = _selectedIds.isNotEmpty && !_adding;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Row(
            children: [
              Text(
                context.tr('addMembers'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
        ),
        Flexible(
          child: candidates.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(context.tr('noDevicesToAdd')),
                  ),
                )
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (context, index) {
                    final candidate = candidates[index];
                    final selected =
                        _selectedIds.contains(candidate.deviceId);
                    return CheckboxListTile(
                      value: selected,
                      onChanged: (checked) {
                        setState(() {
                          if (checked == true) {
                            _selectedIds.add(candidate.deviceId);
                          } else {
                            _selectedIds.remove(candidate.deviceId);
                          }
                        });
                      },
                      secondary: DeviceAvatar(
                        name: candidate.displayName,
                        deviceId: candidate.deviceId,
                      ),
                      title: Text(
                        candidate.displayName,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        // 副标题显示设备名（与设备列表一致，旧端回退在线状态）
                        candidate.deviceName?.isNotEmpty == true
                            ? candidate.deviceName!
                            : (candidate.isOnline ? context.tr('online') : context.tr('offline')),
                        style: TextStyle(
                          fontSize: 12,
                          color:
                              candidate.isOnline ? Colors.green : Colors.grey,
                        ),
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
                onPressed: canAdd ? _addMembers : null,
                child: _adding
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(context.tr('add')),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _addMembers() async {
    if (_selectedIds.isEmpty) return;
    setState(() => _adding = true);
    try {
      await ref
          .read(groupServiceProvider)
          .addMembers(widget.groupId, _selectedIds.toList());
      widget.onDone();
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }
}

class _AddMemberCandidate {
  final String deviceId;
  final String displayName;
  final bool isOnline;
  final String? deviceName;

  const _AddMemberCandidate({
    required this.deviceId,
    required this.displayName,
    required this.isOnline,
    this.deviceName,
  });
}
