import 'dart:io';

import 'chat_permission_provider.dart';
import 'default_chat_permission_provider.dart';
import 'harmonyos_chat_permission_provider.dart';

/// 根据当前运行平台创建合适的 [ChatPermissionProvider] 实现
ChatPermissionProvider createPlatformChatPermissionProvider() {
  if (Platform.operatingSystem == 'ohos') {
    return HarmonyOSChatPermissionProvider();
  }
  return DefaultChatPermissionProvider();
}
