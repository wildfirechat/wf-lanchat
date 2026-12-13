import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../utils/logger.dart';

/// 头像存储服务
///
/// 目录：应用支持目录/avatars/
/// - 本机头像：`self.jpg`（版本号持久化在 DeviceInfoService）
/// - 对端头像缓存：`<deviceId>_<version>.jpg`，文件名即版本记录——
///   启动时扫描目录即可重建"已同步到哪个版本"，无需 DB 列。
class AvatarService {
  final _log = Logger('AvatarService');

  Future<Directory> _avatarsDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'avatars'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 对端头像文件路径（不保证文件存在）
  Future<String> peerAvatarPath(String deviceId, int version) async {
    final dir = await _avatarsDir();
    return p.join(dir.path, '${deviceId}_$version.jpg');
  }

  /// 保存本机头像（压缩后的 JPEG 字节），返回文件路径
  Future<String> saveSelfAvatar(List<int> bytes) async {
    final dir = await _avatarsDir();
    final path = p.join(dir.path, 'self.jpg');
    await File(path).writeAsBytes(bytes, flush: true);
    _log.i('saveSelfAvatar: $path, ${bytes.length} bytes');
    return path;
  }

  /// 清除本机头像
  Future<void> clearSelfAvatar() async {
    final dir = await _avatarsDir();
    final file = File(p.join(dir.path, 'self.jpg'));
    if (await file.exists()) {
      await file.delete();
      _log.i('clearSelfAvatar: deleted');
    }
  }

  /// 读取本机头像字节（响应对端 avatarRequest 用）；未设置返回 null
  Future<List<int>?> readSelfAvatar() async {
    final dir = await _avatarsDir();
    final file = File(p.join(dir.path, 'self.jpg'));
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  /// 本机头像文件路径（文件存在时），供 UI 展示
  Future<String?> selfAvatarPath() async {
    final dir = await _avatarsDir();
    final path = p.join(dir.path, 'self.jpg');
    return File(path).existsSync() ? path : null;
  }

  /// 保存对端头像并清理该设备的旧版本文件，返回新文件路径
  Future<String> savePeerAvatar(
      String deviceId, int version, List<int> bytes) async {
    await clearPeerAvatar(deviceId);
    final path = await peerAvatarPath(deviceId, version);
    await File(path).writeAsBytes(bytes, flush: true);
    _log.i('savePeerAvatar: $path, ${bytes.length} bytes');
    return path;
  }

  /// 删除某设备的全部头像缓存文件（清空头像/换版本时调用）
  Future<void> clearPeerAvatar(String deviceId) async {
    final dir = await _avatarsDir();
    await for (final entity in dir.list()) {
      if (entity is File && p.basename(entity.path).startsWith('${deviceId}_')) {
        await entity.delete();
      }
    }
  }

  /// 扫描缓存目录，重建 deviceId -> (已同步版本, 文件路径)。
  /// 文件名解析失败的条目忽略。
  Future<Map<String, (int, String)>> scanPeerAvatars() async {
    final result = <String, (int, String)>{};
    final dir = await _avatarsDir();
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.endsWith('.jpg') || name == 'self.jpg') continue;
      final underscore = name.lastIndexOf('_');
      if (underscore <= 0) continue;
      final version = int.tryParse(
          name.substring(underscore + 1, name.length - '.jpg'.length));
      if (version == null) continue;
      final deviceId = name.substring(0, underscore);
      final existing = result[deviceId];
      // 同名设备残留多版本时只保留最新
      if (existing == null || version > existing.$1) {
        result[deviceId] = (version, entity.path);
      }
    }
    _log.i('scanPeerAvatars: ${result.length} cached avatars');
    return result;
  }
}
