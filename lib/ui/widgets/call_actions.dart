import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../pc/call_window/main_call_proxy.dart';
import '../../providers/chat_providers.dart';

/// 全平台统一的发起通话入口：桌面端走通话子窗口（MainCallWindowProxy
/// 建窗，WebRTC 引擎在子窗口 isolate），移动端走主窗口 CallService。
/// 返回 null 表示已发起，否则为错误提示文案。
Future<String?> startCallEverywhere(
  WidgetRef ref,
  String deviceId, {
  required bool audioOnly,
}) async {
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    return MainCallWindowProxy.instance
        .startCall(deviceId, audioOnly: audioOnly);
  }
  await ref.read(callServiceInitProvider.future);
  return ref
      .read(callServiceProvider)
      .startCall(deviceId, audioOnly: audioOnly);
}
