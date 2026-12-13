import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_strings.dart';
import '../../services/database.dart';
import '../../theme/app_colors.dart';
import 'device_avatar.dart';

/// 设备列表条目（设备分组列表的数据模型，与平台无关）
class DeviceListEntry {
  final String deviceId;
  final String displayName;
  final bool isOnline;
  final bool isPinned;
  final int lastSeenAt;
  final String? groupId;

  const DeviceListEntry({
    required this.deviceId,
    required this.displayName,
    required this.isOnline,
    required this.isPinned,
    required this.lastSeenAt,
    this.groupId,
  });
}

/// 可折叠分区的设备列表（桌面/移动共用）。
///
/// - 分区顺序：未分组（key 为空字符串）是虚拟分组，顺序值来自
///   [ungroupedSortOrder]（默认 -1 最上），与命名分组的 sortOrder 同场排序；
///   空分组也显示（否则新建分组无处移入设备），组内排序 = 置顶优先 → 在线优先 → 最近联系/名称
/// - [searching] 为 true 时打平为扁平列表（搜索行为不变）
/// - 折叠状态由调用方持有（[collapsedIds]，内存即可不持久化）
/// - 桌面端支持拖拽：设备 tile 包 Draggable，分区头包 DragTarget
class DeviceGroupedList extends StatefulWidget {
  final List<DeviceListEntry> entries;
  final List<DeviceGroup> groups;
  final Set<String> collapsedIds;
  final bool searching;

  /// 未分组分区的排序值（虚拟分组无 DB 行，默认 -1 排在最上）
  final int ungroupedSortOrder;

  /// 设备 tile 由平台自建（复用各自样式/菜单），分组逻辑不影响 tile 内容。
  ///
  /// [bottomDividerColor] 为条目底部发丝线颜色（null 不画）：由列表按
  /// "是否本节最后一条 / 本条或下一条是否选中"算好传给卡片，让选中高亮
  /// 能把分割线一起覆盖。不需要分割线的平台忽略即可。
  final Widget Function(
    BuildContext context,
    DeviceListEntry entry, {
    Color? bottomDividerColor,
  }) tileBuilder;

  /// 当前选中的设备 id（桌面端右侧详情选中态），用于把分割线并入高亮
  final String? selectedDeviceId;

  /// [groupId] 为空字符串表示未分组分区
  final void Function(String groupId) onToggleCollapse;
  final void Function(String groupId, String newName) onRenameGroup;
  final void Function(DeviceGroup group) onDeleteGroup;

  /// 上移/下移：与相邻可见分区交换顺序。
  /// [groupIdA]/[groupIdB] 为空字符串表示未分组分区（由调用方特判落库）
  final void Function(String groupIdA, String groupIdB) onSwapGroupOrder;

  /// 拖拽落点：[groupId] 为 null 表示移到未分组
  final void Function(String deviceId, String? groupId)? onDropDevice;

  const DeviceGroupedList({
    super.key,
    required this.entries,
    required this.groups,
    required this.collapsedIds,
    required this.searching,
    required this.tileBuilder,
    required this.onToggleCollapse,
    required this.onRenameGroup,
    required this.onDeleteGroup,
    required this.onSwapGroupOrder,
    this.selectedDeviceId,
    this.ungroupedSortOrder = -1,
    this.onDropDevice,
  });

  @override
  State<DeviceGroupedList> createState() => _DeviceGroupedListState();
}

class _DeviceGroupedListState extends State<DeviceGroupedList> {
  static const String _ungroupedKey = '';

  /// 正在内联重命名的分区（null = 无）
  String? _editingGroupId;
  TextEditingController? _editController;
  FocusNode? _editFocusNode;

  /// Esc 取消标记：失焦提交时跳过（取消不提交）
  bool _renameCancelled = false;

  bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  void dispose() {
    _editController?.dispose();
    super.dispose();
  }

  /// 组内排序：置顶优先 → 在线优先 → 最近联系/名称（与现状同规则）
  int _compare(DeviceListEntry a, DeviceListEntry b) {
    if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
    if (a.isOnline != b.isOnline) return a.isOnline ? -1 : 1;
    if (a.lastSeenAt != b.lastSeenAt) {
      return b.lastSeenAt.compareTo(a.lastSeenAt);
    }
    return a.displayName.compareTo(b.displayName);
  }

  @override
  Widget build(BuildContext context) {
    final entries = [...widget.entries]..sort(_compare);

    // 搜索时打平：回到扁平列表
    if (widget.searching) {
      return ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: entries.length,
        itemBuilder: (context, index) => _buildDraggableTile(
          entries[index],
          nextDeviceId:
              index + 1 < entries.length ? entries[index + 1].deviceId : null,
          isLast: index == entries.length - 1,
        ),
      );
    }

    final groupIds = widget.groups.map((g) => g.groupId).toSet();
    // 未分组：groupId 为 null 或指向已删除分组的设备（防御）
    final ungrouped = entries
        .where((e) => e.groupId == null || !groupIds.contains(e.groupId))
        .toList();
    // 空分组也显示：新建分组没有成员，隐藏就没处移入设备了
    final visibleGroups = widget.groups.toList();

    // 分区序列：未分组（虚拟，顺序值来自设置）与命名分组同场按顺序值排序
    final sections = <_SectionData>[
      if (ungrouped.isNotEmpty)
        _SectionData(
          key: _ungroupedKey,
          name: context.tr('ungrouped'),
          group: null,
          order: widget.ungroupedSortOrder,
          members: ungrouped,
        ),
      for (final group in visibleGroups)
        _SectionData(
          key: group.groupId,
          name: group.name,
          group: group,
          order: group.sortOrder,
          members: entries.where((e) => e.groupId == group.groupId).toList(),
        ),
    ];
    sections.sort((a, b) {
      final c = a.order.compareTo(b.order);
      if (c != 0) return c;
      // 顺序值相同（交换残留等异常）时未分组在前，保持稳定
      return a.group == null ? -1 : 1;
    });

    final children = [
      for (var i = 0; i < sections.length; i++)
        _buildSection(
          sectionKey: sections[i].key,
          name: sections[i].name,
          members: sections[i].members,
          group: sections[i].group,
          canMoveUp: i > 0,
          canMoveDown: i < sections.length - 1,
          previousKey: i > 0 ? sections[i - 1].key : null,
          nextKey: i < sections.length - 1 ? sections[i + 1].key : null,
        ),
    ];

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 4),
      children: children,
    );
  }

  Widget _buildSection({
    required String sectionKey,
    required String name,
    required List<DeviceListEntry> members,
    required DeviceGroup? group,
    bool canMoveUp = false,
    bool canMoveDown = false,
    String? previousKey,
    String? nextKey,
  }) {
    final collapsed = widget.collapsedIds.contains(sectionKey);

    Widget header = _buildHeader(
      sectionKey: sectionKey,
      name: name,
      count: members.length,
      collapsed: collapsed,
      group: group,
      canMoveUp: canMoveUp,
      canMoveDown: canMoveDown,
      previousKey: previousKey,
      nextKey: nextKey,
    );

    // 桌面端：分区头接受拖拽（未分组分区头也接受，即移出分组）。
    // 分区头内容必须在 builder 内部构建——在外面构建的 widget 对象
    // 会被 DragTarget 的 build 复用，触发框架构建目标断言。
    if (_isDesktop && widget.onDropDevice != null) {
      header = DragTarget<String>(
        onWillAcceptWithDetails: (details) => true,
        onAcceptWithDetails: (details) =>
            widget.onDropDevice!(details.data, group?.groupId),
        builder: (context, candidateData, rejectedData) {
          return Container(
            color: candidateData.isNotEmpty
                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.12)
                : null,
            child: _buildHeader(
              sectionKey: sectionKey,
              name: name,
              count: members.length,
              collapsed: collapsed,
              group: group,
              canMoveUp: canMoveUp,
              canMoveDown: canMoveDown,
              previousKey: previousKey,
              nextKey: nextKey,
            ),
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        if (!collapsed)
          for (var i = 0; i < members.length; i++)
            _buildDraggableTile(
              members[i],
              nextDeviceId:
                  i + 1 < members.length ? members[i + 1].deviceId : null,
              isLast: i == members.length - 1,
            ),
      ],
    );
  }

  Widget _buildHeader({
    required String sectionKey,
    required String name,
    required int count,
    required bool collapsed,
    required DeviceGroup? group,
    required bool canMoveUp,
    required bool canMoveDown,
    String? previousKey,
    String? nextKey,
  }) {
    final isEditing = _editingGroupId == sectionKey;

    return GestureDetector(
      // 桌面右键 / 移动长按：分区操作菜单（重命名/删除/排序）。
      // 右键跟随鼠标位置，长按跟随手指位置；未分组也弹菜单（仅排序项）
      onSecondaryTapDown: (details) => _showSectionMenu(
        sectionKey,
        group,
        details.globalPosition,
        canMoveUp: canMoveUp,
        canMoveDown: canMoveDown,
        previousKey: previousKey,
        nextKey: nextKey,
      ),
      onLongPressStart: (details) => _showSectionMenu(
        sectionKey,
        group,
        details.globalPosition,
        canMoveUp: canMoveUp,
        canMoveDown: canMoveDown,
        previousKey: previousKey,
        nextKey: nextKey,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            // 箭头区：点击折叠/展开
            InkWell(
              onTap: isEditing ? null : () => widget.onToggleCollapse(sectionKey),
              child: Icon(
                collapsed ? Icons.chevron_right : Icons.expand_more,
                size: 18,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 4),
            if (isEditing)
              Expanded(child: _buildRenameField(group!))
            else ...[
              // 组名：点击折叠/展开，长按进入内联改名（真实分组）；
              // 未分组是内置虚拟分组，不可改名
              Flexible(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => widget.onToggleCollapse(sectionKey),
                  onLongPress:
                      group != null ? () => _startRename(group) : null,
                  child: Text(
                    name,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              InkWell(
                onTap: () => widget.onToggleCollapse(sectionKey),
                child: Text(
                  '（$count）',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 内联重命名输入框：原名填充、自动全选、Enter 提交 / Esc 取消 /
  /// 点击其他位置（失焦）也提交
  Widget _buildRenameField(DeviceGroup group) {
    final controller = _editController!;
    return SizedBox(
      height: 32,
      child: Focus(
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _renameCancelled = true;
            _cancelRename();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: TextField(
          controller: controller,
          focusNode: _editFocusNode,
          autofocus: true,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            isDense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => _submitRename(group),
        ),
      ),
    );
  }

  void _startRename(DeviceGroup group) {
    _editFocusNode?.dispose();
    _editFocusNode = FocusNode();
    _renameCancelled = false;
    _editFocusNode!.addListener(() {
      // 失焦提交（Esc 已取消的除外）
      if (_editFocusNode!.hasFocus) return;
      if (_editingGroupId == group.groupId && !_renameCancelled) {
        _submitRename(group);
      }
    });
    _editController?.dispose();
    final controller = TextEditingController(text: group.name);
    // 自动全选
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: group.name.length,
    );
    setState(() {
      _editingGroupId = group.groupId;
      _editController = controller;
    });
  }

  void _cancelRename() {
    setState(() => _editingGroupId = null);
  }

  void _submitRename(DeviceGroup group) {
    final name = _editController?.text.trim() ?? '';
    setState(() => _editingGroupId = null);
    if (name.isEmpty || name == group.name) return;
    widget.onRenameGroup(group.groupId, name);
  }

  /// 分区操作菜单：重命名 / 上移 / 下移 / 删除分组。
  /// 未分组（[group] 为 null）是虚拟分组，菜单只保留排序项。
  /// [globalPosition] 右键时的鼠标位置（菜单跟随鼠标）；
  /// 移动端长按传 null，回退到分区头位置。
  void _showSectionMenu(
    String sectionKey,
    DeviceGroup? group,
    Offset? globalPosition, {
    required bool canMoveUp,
    required bool canMoveDown,
    String? previousKey,
    String? nextKey,
  }) {
    final items = <PopupMenuEntry<String>>[
      if (group != null)
        PopupMenuItem(
          value: 'rename',
          child: Text(context.tr('renameGroup')),
        ),
      if (canMoveUp)
        PopupMenuItem(
          value: 'up',
          child: Text(context.tr('moveUp')),
        ),
      if (canMoveDown)
        PopupMenuItem(
          value: 'down',
          child: Text(context.tr('moveDown')),
        ),
      if (group != null)
        PopupMenuItem(
          value: 'delete',
          child: Text(
            context.tr('deleteGroup'),
            style: const TextStyle(color: Colors.red),
          ),
        ),
    ];
    // 未分组且无相邻分区时没有任何可操作项，不弹空菜单
    if (items.isEmpty) return;

    final overlay =
        Navigator.of(context).overlay?.context.findRenderObject() as RenderBox?;
    final local = globalPosition != null && overlay != null
        ? overlay.globalToLocal(globalPosition)
        : null;
    final renderBox = local == null ? context.findRenderObject() as RenderBox? : null;
    final position = local ??
        (renderBox != null && overlay != null
            ? renderBox.localToGlobal(Offset.zero, ancestor: overlay)
            : Offset.zero);

    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: items,
    ).then((value) {
      if (!mounted || value == null) return;
      switch (value) {
        case 'rename':
          if (group != null) _startRename(group);
          break;
        case 'up':
          if (previousKey != null) {
            widget.onSwapGroupOrder(sectionKey, previousKey);
          }
          break;
        case 'down':
          if (nextKey != null) {
            widget.onSwapGroupOrder(sectionKey, nextKey);
          }
          break;
        case 'delete':
          if (group != null) widget.onDeleteGroup(group);
          break;
      }
    });
  }

  /// 条目底部分割线颜色：本条或下一条选中时用选中底色（让高亮连成一片），
  /// 否则用最浅的柔和发丝线；本节最后一条不画线（[bottomDividerColor] 为 null）
  Color _dividerColor(String deviceId, String? nextDeviceId) {
    final selected = widget.selectedDeviceId;
    final colors = context.colors;
    return selected != null &&
            (deviceId == selected || nextDeviceId == selected)
        ? colors.cellSelectedDesktop
        : colors.hairlineSoft;
  }

  /// 桌面端：设备 tile 可拖拽（data = deviceId，feedback 为小号半透明头像）
  Widget _buildDraggableTile(
    DeviceListEntry entry, {
    String? nextDeviceId,
    bool isLast = false,
  }) {
    final dividerColor =
        isLast ? null : _dividerColor(entry.deviceId, nextDeviceId);
    Widget tile() => widget.tileBuilder(
          context,
          entry,
          bottomDividerColor: dividerColor,
        );

    if (!_isDesktop || widget.onDropDevice == null) {
      return tile();
    }

    final name =
        entry.displayName.isNotEmpty ? entry.displayName : context.tr('user');
    return Draggable<String>(
      data: entry.deviceId,
      feedback: Material(
        color: Colors.transparent,
        child: Opacity(
          opacity: 0.7,
          child: DeviceAvatar(name: name, deviceId: entry.deviceId),
        ),
      ),
      // child 与 childWhenDragging 必须是两个独立实例：
      // 复用同一实例会把 tile 里的 ConsumerWidget 挂载两次，重建时崩框架断言
      childWhenDragging: Opacity(opacity: 0.4, child: tile()),
      child: tile(),
    );
  }
}

/// 分区排序用的内部数据（key 为空字符串表示未分组虚拟分区）
class _SectionData {
  final String key;
  final String name;
  final DeviceGroup? group;
  final int order;
  final List<DeviceListEntry> members;

  const _SectionData({
    required this.key,
    required this.name,
    required this.group,
    required this.order,
    required this.members,
  });
}
