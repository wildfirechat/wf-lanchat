import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_strings.dart';
import '../../providers/chat_providers.dart';
import 'device_avatar.dart';

/// 群头像：成员头像拼接（最多 9 人九宫格，微信风格）。
///
/// 成员昵称/头像实时解析（knownDevices/在线列表 + avatarPathsProvider），
/// 成员换头像后群头像随之更新。无成员时回退群图标。
class GroupAvatar extends ConsumerWidget {
  final String groupId;

  /// 整体边长（方形）
  final double size;

  const GroupAvatar({super.key, required this.groupId, this.size = 40});

  /// 每行人数分布（微信经典布局）：
  /// 3 人 1+2，4 人 2+2，5 人 2+3，6 人 3+3，7 人 1+3+3，8 人 2+3+3
  static List<int> _rowLayout(int count) => switch (count) {
        1 => [1],
        2 => [2],
        3 => [1, 2],
        4 => [2, 2],
        5 => [2, 3],
        6 => [3, 3],
        7 => [1, 3, 3],
        8 => [2, 3, 3],
        _ => [3, 3, 3],
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final members = ref.watch(groupMembersProvider(groupId)).valueOrNull ?? [];
    // 昵称表走共享 provider，不在这里重复遍历全量设备
    final names = ref.watch(displayNamesProvider);

    final cells = [
      for (final m in members)
        if (m.role != 'kicked')
          (
            id: m.deviceId,
            name: names[m.deviceId]?.isNotEmpty == true
                ? names[m.deviceId]!
                : context.tr('user'),
          ),
    ].take(9).toList();

    final borderRadius = BorderRadius.circular(size * 0.12);
    if (cells.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Colors.grey[400],
          borderRadius: borderRadius,
        ),
        child: Icon(Icons.group, color: Colors.white, size: size * 0.55),
      );
    }

    // 单格边长按人数自适应：1 人占满、2~4 人按 2 列、5~9 人按 3 列，
    // 避免人数少时格子过小、四周留白过大
    final cell = cells.length <= 1
        ? size
        : (cells.length <= 4 ? size / 2 : size / 3);
    final rows = _rowLayout(cells.length);
    var index = 0;

    return ClipRRect(
      borderRadius: borderRadius,
      child: Container(
        width: size,
        height: size,
        color: Colors.grey[300],
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final count in rows)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < count; i++, index++)
                    Padding(
                      // 1px 间隙透出容器灰底，形成网格线和外框
                      padding: const EdgeInsets.all(1),
                      child: DeviceAvatar(
                        name: cells[index].name,
                        deviceId: cells[index].id,
                        radius: cell / 2 - 1,
                        fontSize: cell * 0.42,
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
