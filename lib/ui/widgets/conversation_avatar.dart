import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';

/// 会话头像 + 右上角未读角标（微信形态）：
/// 未静音显示未读计数（>99 显示 99+）；免打扰会话只显示小红点。
class ConversationAvatar extends StatelessWidget {
  final Widget avatar;
  final int unreadCount;
  final bool isMuted;

  const ConversationAvatar({
    super.key,
    required this.avatar,
    required this.unreadCount,
    this.isMuted = false,
  });

  @override
  Widget build(BuildContext context) {
    if (unreadCount <= 0) return avatar;
    final badgeColor = context.colors.badge;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        avatar,
        Positioned(
          right: -8,
          top: -8,
          child: isMuted
              ? Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: badgeColor,
                    shape: BoxShape.circle,
                  ),
                )
              : Container(
                  constraints: const BoxConstraints(minWidth: 18),
                  height: 18,
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  decoration: BoxDecoration(
                    color: badgeColor,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    unreadCount > 99 ? '99+' : '$unreadCount',
                    style: const TextStyle(
                      fontSize: 10,
                      color: Colors.white,
                      height: 1,
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}
