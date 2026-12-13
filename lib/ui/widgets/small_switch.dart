import 'package:flutter/material.dart';

/// 全局统一的小号滑动开关：Material Switch 默认尺寸偏大，
/// 与设置页 13/14 号字的密度不匹配，统一按 0.8 缩放。
/// 应用内所有开关都用它，不要直接用 Switch/SwitchListTile。
class SmallSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const SmallSwitch({super.key, required this.value, this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Transform.scale(
      scale: 0.8,
      child: Switch(value: value, onChanged: onChanged),
    );
  }
}
