import '../utils/logger.dart';
import 'chat_permission_provider.dart';

/// HarmonyOS NEXT 权限提供者实现
///
/// 当前为占位实现。HarmonyOS NEXT 构建时建议引入 `permission_handler_ohos`：
///
/// ```yaml
/// dependencies:
///   permission_handler_ohos:
///     git:
///       url: https://gitcode.com/openharmony-sig/flutter_permission_handler.git
///       path: permission_handler_ohos
///       ref: br_permission_handler_v11.3.1_ohos
/// ```
///
/// 同时需要在 `ohos/entry/src/main/module.json5` 中声明对应权限。
/// 在完整实现前，默认返回 `true`，依赖静态权限声明。
class HarmonyOSChatPermissionProvider implements ChatPermissionProvider {
  final _log = Logger('HarmonyOSChatPermissionProvider');

  bool _warn(String method) {
    _log.w('$method: HarmonyOS NEXT should use permission_handler_ohos');
    return true;
  }

  @override
  Future<bool> requestMicrophone() async => _warn('requestMicrophone');

  @override
  Future<bool> requestCamera() async => _warn('requestCamera');

  @override
  Future<bool> requestPhotos() async => _warn('requestPhotos');

  @override
  Future<bool> requestStorage() async => _warn('requestStorage');
}
