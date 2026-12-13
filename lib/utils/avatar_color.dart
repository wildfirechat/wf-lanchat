import 'package:flutter/material.dart';

/// 头像底色：按名称哈希从调色板中确定性取色，同一个人各处显示一致。
///
/// 调色板刻意避开了会话/设备列表的背景色（#EEEEF0、#E6E6E7、白/灰阶）
/// 和列表选中色（淡蓝 #DCE6F7），保证头像在列表里清晰可辨；
/// 均为中低饱和度的柔和彩色（莫兰迪式降饱和），配白色文字可读性良好。
const _palette = <Color>[
  Color(0xFF5F83C4), // 蓝
  Color(0xFF7B87C6), // 靛蓝
  Color(0xFF9A7FC4), // 紫
  Color(0xFFC27FA8), // 粉
  Color(0xFFC97272), // 红
  Color(0xFFD59A5B), // 橙
  Color(0xFFA08667), // 棕
  Color(0xFF6BA8A4), // 青
];

/// 由显示名计算头像底色（纯函数，无状态）
Color avatarColorFor(String name) {
  if (name.isEmpty) return _palette[0];
  var hash = 0;
  for (final unit in name.codeUnits) {
    hash = (hash * 31 + unit) & 0x7FFFFFFF;
  }
  return _palette[hash % _palette.length];
}
