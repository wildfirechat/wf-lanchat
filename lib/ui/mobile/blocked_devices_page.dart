import 'package:flutter/material.dart';
import '../../l10n/app_strings.dart';

import '../widgets/blocked_devices_view.dart';

/// 移动端黑名单页（被屏蔽设备管理）
class BlockedDevicesPage extends StatelessWidget {
  const BlockedDevicesPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('blacklist'))),
      body: const BlockedDevicesView(),
    );
  }
}
