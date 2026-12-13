import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/online_device.dart';
import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../services/database.dart';
import '../../theme/app_colors.dart';
import '../widgets/device_avatar.dart';
import '../widgets/device_group_picker.dart';
import '../widgets/device_grouped_list.dart';
import 'device_detail_page.dart';

/// 设备列表页
///
/// 展示所有已知设备（缓存的在线/离线设备），不再显示加载中。
/// 顶部搜索栏可按昵称过滤设备。
class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({super.key});

  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  String _searchText = '';

  /// 设备分组列表的折叠分区（内存即可，不持久化）
  final Set<String> _collapsedGroupIds = {};

  @override
  Widget build(BuildContext context) {
    final knownDevicesAsync = ref.watch(knownDevicesProvider);
    final onlineDevicesAsync = ref.watch(onlineDevicesProvider);
    final conversationsAsync = ref.watch(conversationsProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('devices')),
        actions: [
          // 新建分组入口（导航栏右上角）
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: context.tr('newDeviceGroup'),
            onPressed: () => showNewDeviceGroupDialog(context),
          ),
        ],
      ),
      body: Column(
        children: [
          _buildSearchBox(),
          Expanded(
            child: knownDevicesAsync.when(
              data: (knownDevices) => _buildList(
                context,
                knownDevices,
                onlineDevicesAsync.valueOrNull ?? [],
                conversationsAsync.valueOrNull ?? [],
              ),
              loading: () => const SizedBox.shrink(),
              error: (err, stack) => Center(child: Text(context.trp('loadFailed', {'error': '$err'}))),
            ),
          ),
        ],
      ),
    );
  }

  /// 设备列表顶部搜索栏：按昵称过滤（样式与会话页搜索框一致）
  Widget _buildSearchBox() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: SizedBox(
        height: 36,
        child: TextField(
          decoration: InputDecoration(
            hintText: context.tr('searchDevices'),
            hintStyle:
                TextStyle(fontSize: 14, color: context.colors.textSecondary),
            prefixIcon:
                Icon(Icons.search, size: 20, color: context.colors.textSecondary),
            prefixIconConstraints:
                const BoxConstraints(minWidth: 36, minHeight: 36),
            filled: true,
            fillColor: context.colors.searchBg,
            contentPadding: EdgeInsets.zero,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide.none,
            ),
          ),
          onChanged: (value) => setState(() => _searchText = value.trim()),
        ),
      ),
    );
  }

  Widget _buildList(
    BuildContext context,
    List<KnownDevice> knownDevices,
    List<OnlineDevice> onlineDevices,
    List<Conversation> conversations,
  ) {
    // 黑名单设备不显示（只能去黑名单列表找到）
    final blockedIds = ref.watch(blockedDevicesProvider).valueOrNull ?? {};
    knownDevices =
        knownDevices.where((d) => !blockedIds.contains(d.id)).toList();
    onlineDevices = onlineDevices
        .where((d) => !blockedIds.contains(d.deviceId))
        .toList();
    final onlineMap = {for (final d in onlineDevices) d.deviceId: d};
    final conversationMap = {for (final c in conversations) c.id: c};
    final knownIds = knownDevices.map((d) => d.id).toSet();

    final allItems = <_DeviceListItem>[
      ...knownDevices.map((d) {
        final online = onlineMap[d.id];
        return _DeviceListItem(
          deviceId: d.id,
          // 本地备注优先于对方昵称
          displayName: d.effectiveName,
          isOnline: online != null,
          deviceName: online?.deviceName ?? d.deviceName,
          ip: online?.ip,
          port: online?.port,
          lastSeenAt: d.lastSeenAt,
          groupId: d.groupId,
        );
      }),
      ...onlineDevices
          .where((d) => !knownIds.contains(d.deviceId))
          .map((d) => _DeviceListItem(
                deviceId: d.deviceId,
                displayName: d.displayName,
                isOnline: true,
                deviceName: d.deviceName,
                ip: d.ip,
                port: d.port,
                lastSeenAt: d.lastSeenAt.millisecondsSinceEpoch,
              )),
    ];

    if (allItems.isEmpty) {
      return Center(child: Text(context.tr('noDevices')));
    }

    // 按昵称过滤（大小写不敏感）
    final keyword = _searchText.toLowerCase();
    final filtered = keyword.isEmpty
        ? allItems
        : allItems
            .where((d) => d.displayName.toLowerCase().contains(keyword))
            .toList();
    if (filtered.isEmpty) {
      return Center(child: Text(context.tr('noMatchDevices')));
    }

    // 可折叠分区列表：未分组最上，命名分组按 sortOrder；搜索时打平
    final itemById = {for (final item in filtered) item.deviceId: item};
    final deviceGroups = ref.watch(deviceGroupsProvider).valueOrNull ?? [];
    final entries = [
      for (final item in filtered)
        DeviceListEntry(
          deviceId: item.deviceId,
          displayName: item.displayName,
          isOnline: item.isOnline,
          isPinned: conversationMap[item.deviceId]?.isPinned ?? false,
          lastSeenAt: item.lastSeenAt,
          groupId: item.groupId,
        ),
    ];

    return DeviceGroupedList(
      entries: entries,
      groups: deviceGroups,
      collapsedIds: _collapsedGroupIds,
      searching: keyword.isNotEmpty,
      ungroupedSortOrder: ref.watch(ungroupedSortOrderProvider),
      tileBuilder: (context, entry, {bottomDividerColor}) =>
          _buildDeviceTile(context, itemById[entry.deviceId]!),
      onToggleCollapse: (groupId) => setState(() {
        if (!_collapsedGroupIds.remove(groupId)) {
          _collapsedGroupIds.add(groupId);
        }
      }),
      onRenameGroup: (groupId, name) =>
          ref.read(dbProvider).updateDeviceGroupName(groupId, name),
      onDeleteGroup: _confirmDeleteDeviceGroup,
      onSwapGroupOrder: _swapDeviceGroupOrder,
      onDropDevice: (deviceId, groupId) =>
          ref.read(dbProvider).setDeviceGroup(deviceId, groupId),
    );
  }

  /// 上移/下移：相邻分区交换顺序。
  /// 任一方为空字符串表示未分组（虚拟分区，顺序存在设置里），
  /// 与相邻命名分组互换排序值；双方都是命名分组则直接交换 DB sortOrder。
  Future<void> _swapDeviceGroupOrder(String a, String b) async {
    if (a.isNotEmpty && b.isNotEmpty) {
      await ref.read(dbProvider).swapGroupOrder(a, b);
      return;
    }
    final groupId = a.isEmpty ? b : a;
    final groups = ref.read(deviceGroupsProvider).valueOrNull ?? [];
    DeviceGroup? group;
    for (final g in groups) {
      if (g.groupId == groupId) {
        group = g;
        break;
      }
    }
    if (group == null) return;
    final oldUngroupedOrder = ref.read(ungroupedSortOrderProvider);
    await ref
        .read(ungroupedSortOrderProvider.notifier)
        .setOrder(group.sortOrder);
    await ref
        .read(dbProvider)
        .updateDeviceGroupSortOrder(groupId, oldUngroupedOrder);
  }

  /// 删除分组确认：成员回落未分组，不删设备
  Future<void> _confirmDeleteDeviceGroup(DeviceGroup group) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.tr('deleteGroup')),
        content: Text(context.trp('deleteGroupConfirm', {'name': group.name})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.tr('delete'),
                style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(dbProvider).deleteDeviceGroup(group.groupId);
    }
  }

  /// 设备 tile 长按菜单：置顶 / 移动到分组 / 删除（删除仅离线设备）
  void _showDeviceTileMenu(_DeviceListItem item, bool isPinned) {
    final displayName =
        item.displayName.isNotEmpty ? item.displayName : context.tr('user');

    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                  isPinned ? Icons.push_pin_outlined : Icons.push_pin),
              title: Text(isPinned ? context.tr('unpin') : context.tr('pin')),
              onTap: () async {
                Navigator.pop(sheetContext);
                await ref.read(chatServiceProvider).pinConversation(
                      item.deviceId,
                      !isPinned,
                      displayName: displayName,
                    );
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outline),
              title: Text(context.tr('moveToGroup')),
              onTap: () async {
                Navigator.pop(sheetContext);
                final selected = await showDeviceGroupPicker(
                  context,
                  currentGroupId: item.groupId,
                );
                if (selected == null) return;
                await ref.read(dbProvider).setDeviceGroup(
                    item.deviceId, selected.isEmpty ? null : selected);
              },
            ),
            if (!item.isOnline)
              ListTile(
                leading: const Icon(Icons.delete, color: Colors.red),
                title: Text(context.tr('delete'),
                    style: const TextStyle(color: Colors.red)),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  await _confirmDeleteDevice(item.deviceId, displayName);
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDeleteDevice(String deviceId, String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.tr('deleteDevice')),
        content: Text(context.trp('confirmDeleteDevice', {'name': name})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.tr('delete'),
                style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final service = ref.read(chatServiceProvider);
      await service.deleteConversation(deviceId);
      await service.deleteKnownDevice(deviceId);
    }
  }

  Widget _buildDeviceTile(BuildContext context, _DeviceListItem item) {
    final displayName = item.displayName.isNotEmpty ? item.displayName : context.tr('user');
    // 在线状态由头像右下角的状态点表达，条目文字不再随在线状态压灰
    final isPinned = ref
            .watch(conversationsProvider)
            .valueOrNull
            ?.where((c) => c.id == item.deviceId)
            .firstOrNull
            ?.isPinned ??
        false;

    return ListTile(
      leading: DeviceAvatar(
        name: displayName,
        deviceId: item.deviceId,
        showOnlineDot: true,
        isOnline: item.isOnline,
      ),
      title: Text(
        displayName,
        overflow: TextOverflow.ellipsis,
      ),
      // 副标题显示设备名（旧版本对端广播不带设备名时回退在线状态）
      subtitle: Text(
        item.deviceName?.isNotEmpty == true
            ? item.deviceName!
            : (item.isOnline ? context.tr('online') : context.tr('offline')),
      ),
      onTap: () => _openDetail(context, item),
      // 长按菜单：置顶 / 移动到分组 / 删除
      onLongPress: () => _showDeviceTileMenu(item, isPinned),
    );
  }

  void _openDetail(BuildContext context, _DeviceListItem item) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DeviceDetailPage(
          deviceId: item.deviceId,
          displayName: item.displayName.isNotEmpty ? item.displayName : context.tr('user'),
          isOnline: item.isOnline,
          ip: item.ip,
          port: item.port,
        ),
      ),
    );
  }
}

class _DeviceListItem {
  final String deviceId;
  final String displayName;
  final bool isOnline;
  final String? deviceName;
  final String? ip;
  final int? port;
  final int lastSeenAt;
  final String? groupId;

  _DeviceListItem({
    required this.deviceId,
    required this.displayName,
    required this.isOnline,
    this.deviceName,
    this.ip,
    this.port,
    required this.lastSeenAt,
    this.groupId,
  });
}
