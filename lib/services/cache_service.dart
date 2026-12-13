import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../utils/logger.dart';

/// 缓存清理服务
///
/// 负责计算并清理系统临时目录和应用缓存目录中的文件。
/// 聊天记录、接收文件等保存在应用文档目录，不会被清理。
class CacheService {
  final _log = Logger('CacheService');

  /// 计算当前缓存大小（字节）
  Future<int> getCacheSize() async {
    _log.d('getCacheSize start');
    int total = 0;
    try {
      final tempDir = await getTemporaryDirectory();
      total += await _calculateDirSize(tempDir);
    } catch (e, stack) {
      _log.e('getCacheSize temp error', e, stack);
    }
    try {
      final appCacheDir = await getApplicationCacheDirectory();
      total += await _calculateDirSize(appCacheDir);
    } catch (e, stack) {
      _log.e('getCacheSize app cache error', e, stack);
    }
    _log.i('getCacheSize result=$total');
    return total;
  }

  /// 清理缓存，返回释放的字节数
  Future<int> clearCache() async {
    final before = await getCacheSize();
    _log.i('clearCache start, current=$before');

    try {
      final tempDir = await getTemporaryDirectory();
      await _deleteDirContents(tempDir);
    } catch (e, stack) {
      _log.e('clearCache temp error', e, stack);
    }

    try {
      final appCacheDir = await getApplicationCacheDirectory();
      await _deleteDirContents(appCacheDir);
    } catch (e, stack) {
      _log.e('clearCache app cache error', e, stack);
    }

    final after = await getCacheSize();
    final freed = before - after;
    _log.i('clearCache done, freed=$freed, remaining=$after');
    return freed;
  }

  Future<void> _deleteDirContents(Directory dir) async {
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      try {
        await entity.delete(recursive: true);
        _log.d('deleted ${entity.path}');
      } catch (e) {
        _log.w('delete failed ${entity.path}: $e');
      }
    }
  }

  Future<int> _calculateDirSize(Directory dir) async {
    if (!await dir.exists()) return 0;
    int total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } catch (e) {
          _log.w('length failed ${entity.path}: $e');
        }
      }
    }
    return total;
  }

  /// 将字节数格式化为人类可读字符串
  static String formatSize(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var size = bytes.toDouble();
    var index = 0;
    while (size >= 1024 && index < units.length - 1) {
      size /= 1024;
      index++;
    }
    return '${size.toStringAsFixed(index == 0 ? 0 : 2)} ${units[index]}';
  }
}
