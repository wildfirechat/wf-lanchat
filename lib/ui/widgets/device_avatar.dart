import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../utils/avatar_color.dart';

/// 统一设备头像：圆角方形（不用圆形）。对方已同步头像（或本机已设置头像）
/// 显示图片，否则回退到"颜色 + 首字符"的默认头像。
///
/// [deviceId] 为 null 时始终使用默认头像（用于只知名称的场景）。
class DeviceAvatar extends ConsumerWidget {
  final String? deviceId;
  final String name;
  final double radius;
  final double? fontSize;

  /// 是否在头像右下角显示在线状态点（带白色描边，仅列表类场景使用）：
  /// 在线绿点、离线灰点（离线灰点可用 [showOfflineDot] 关闭）
  final bool showOnlineDot;

  /// 在线状态（仅 [showOnlineDot] 为 true 时生效）：绿点/灰点
  final bool isOnline;

  /// 离线时是否显示灰点（仅 [showOnlineDot] 为 true 时生效）；
  /// 会话列表等场景置 false，离线不显示任何状态点
  final bool showOfflineDot;

  const DeviceAvatar({
    super.key,
    required this.name,
    this.deviceId,
    this.radius = 20,
    this.fontSize,
    this.showOnlineDot = false,
    this.isOnline = true,
    this.showOfflineDot = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = deviceId;
    final path = id == null
        ? null
        : ref.watch(avatarPathsProvider).valueOrNull?[id];
    final size = radius * 2;

    final avatar = ClipRRect(
      // 圆角方形：圆角半径随尺寸缩放（40px 头像约 5px 圆角）
      borderRadius: BorderRadius.circular(radius * 0.25),
      child: Container(
        width: size,
        height: size,
        color: avatarColorFor(name),
        child: path != null
            ? Image(
                // 按显示尺寸解码：九宫格小格子不用吃 256px 原图内存
                image: ResizeImage(
                  FileImage(File(path)),
                  width:
                      (size * MediaQuery.devicePixelRatioOf(context)).round(),
                ),
                width: size,
                height: size,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              )
            : Center(
                child: Text(
                  name.isNotEmpty ? name[0] : '?',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: fontSize,
                  ),
                ),
              ),
      ),
    );

    // 离线且不显示灰点时，直接返回无状态点的头像
    if (!showOnlineDot || (!isOnline && !showOfflineDot)) return avatar;
    final dotSize = radius * 0.6;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        avatar,
        Positioned(
          right: -1,
          bottom: -1,
          child: Container(
            width: dotSize,
            height: dotSize,
            decoration: BoxDecoration(
              // 在线绿点、离线灰点：状态全靠点表达，条目不再压灰
              color: isOnline ? Colors.green : Colors.grey,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
          ),
        ),
      ],
    );
  }
}
