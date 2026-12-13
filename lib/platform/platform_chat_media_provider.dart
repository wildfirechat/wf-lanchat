import 'dart:io';

import 'chat_media_provider.dart';
import 'default_chat_media_provider.dart';
import 'harmonyos_chat_media_provider.dart';

/// 根据当前运行平台创建合适的 [ChatMediaProvider] 实现
///
/// - Android / iOS / Windows / macOS / Linux：使用 [DefaultChatMediaProvider]
/// - HarmonyOS NEXT（`Platform.operatingSystem == 'ohos'`）：使用 [HarmonyOSChatMediaProvider]
ChatMediaProvider createPlatformChatMediaProvider() {
  if (Platform.operatingSystem == 'ohos') {
    return HarmonyOSChatMediaProvider();
  }
  return DefaultChatMediaProvider();
}
