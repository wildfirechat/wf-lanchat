import 'dart:io';

import 'package:permission_handler/permission_handler.dart';

import '../utils/logger.dart';
import 'chat_permission_provider.dart';

/// 默认权限提供者实现
///
/// 使用 pub.dev 的 `permission_handler`，支持 Android / iOS / Windows / macOS / Linux。
class DefaultChatPermissionProvider implements ChatPermissionProvider {
  final _log = Logger('DefaultChatPermissionProvider');

  /// 桌面端（Windows/macOS/Linux）没有运行时权限概念，直接放行。
  bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  Future<bool> requestMicrophone() async =>
      _isDesktop ? true : _request(Permission.microphone, 'microphone');

  @override
  Future<bool> requestCamera() async =>
      _isDesktop ? true : _request(Permission.camera, 'camera');

  @override
  Future<bool> requestPhotos() async {
    // 桌面端直接放行（无运行时权限概念）。
    // iOS 也直接放行：image_picker 在 iOS 14+ 走 PHPicker（系统照片选择器），
    // 无需相册权限；提前请求 Permission.photos 反而会在用户拒绝后
    // 错误地拦截本可正常使用的相册选择。
    if (_isDesktop || Platform.isIOS) return true;
    return _request(Permission.photos, 'photos');
  }

  @override
  Future<bool> requestStorage() async {
    // 桌面端直接放行：permission_handler 在桌面平台对 storage 返回不授权，
    // 会导致文件选择器根本不会弹出（附件按钮"没有响应"的原因）。
    // iOS 同样直接放行：iOS 没有"存储权限"概念，文件选择走系统 document
    // picker（无需任何权限）；permission_handler 的 Permission.storage 在
    // iOS 上返回 denied，会让文件选择器永远打不开。
    if (_isDesktop || Platform.isIOS) return true;
    // Android 13+ 使用细分权限，permission_handler 内部会处理
    final status = await Permission.storage.request();
    _log.i('requestStorage: $status');
    return status.isGranted || status.isLimited;
  }

  Future<bool> _request(Permission permission, String name) async {
    try {
      final status = await permission.request();
      _log.i('request $name: $status');
      return status.isGranted || status.isLimited;
    } catch (e) {
      _log.e('request $name failed', e);
      return false;
    }
  }
}
