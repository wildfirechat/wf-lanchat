import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../utils/logger.dart';
import 'settings_service.dart';

/// 本地文件存储服务
class FileStorageService {
  final _log = Logger('FileStorageService');
  static const _filesDirName = 'files';
  final SettingsService _settingsService = SettingsService();

  /// 会话 id 转成文件系统安全的目录名。
  ///
  /// 群会话 id 约定为 `group:<groupId>`，其中 `:` 在 Windows 上是非法
  /// 路径字符（errno 267），直接当目录名会让群图片/文件发送/接收失败。
  /// 把各平台非法字符统一替换为 `_`，再去掉 Windows 不允许的结尾空格/点。
  /// 设备 id 是十六进制指纹，不受影响；老版本在 macOS/Linux 上已生成的
  /// `group:...` 目录仍按数据库里的绝对路径访问，不受本次变更影响。
  static String conversationDirName(String conversationId) {
    final sanitized = conversationId.replaceAll(
      RegExp(r'[<>:"/\\|?*\x00-\x1F]'),
      '_',
    );
    final trimmed = sanitized.replaceAll(RegExp(r'[ .]+$'), '');
    return trimmed.isEmpty ? 'conversation' : trimmed;
  }

  Future<Directory> _getConversationDir(String conversationId) async {
    // 自定义保存根目录（桌面端设置项）优先；未设置用默认应用文档目录。
    // 存量 filePath 是绝对路径不迁移，只影响新接收/新发送的文件。
    final dirName = conversationDirName(conversationId);
    final customRoot = await _settingsService.getFileSaveRoot();
    final dir = customRoot != null
        ? Directory(p.join(customRoot, dirName))
        : Directory(p.join(
            (await getApplicationDocumentsDirectory()).path,
            _filesDirName,
            dirName,
          ));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 会话目录的绝对路径（文件夹消息接收时用来定位目标目录）
  Future<String> conversationDirPath(String conversationId) async {
    final dir = await _getConversationDir(conversationId);
    return dir.path;
  }

  /// 文件夹消息的落盘目录：会话目录下以文件夹名命名的子目录。
  /// 名字按文件系统安全字符清洗；同名目录直接复用（重发/补发幂等）。
  Future<String> folderPath(String conversationId, String folderName) async {
    final dir = await _getConversationDir(conversationId);
    return p.join(dir.path, conversationDirName(folderName));
  }

  /// 计算接收文件的唯一目标路径（重名自动加 `_N` 后缀），不写盘。
  /// 供分片传输 finalize 落位使用（临时文件 rename 过来）。
  Future<String> allocateReceivedFilePath(
    String conversationId,
    String fileName,
  ) async {
    final dir = await _getConversationDir(conversationId);
    return _uniquePath(dir.path, fileName);
  }

  Future<String> _uniquePath(String dirPath, String fileName) async {
    var localPath = p.join(dirPath, fileName);
    if (await File(localPath).exists()) {
      final ext = p.extension(fileName);
      final base = p.basenameWithoutExtension(fileName);
      var index = 1;
      do {
        localPath = p.join(dirPath, '${base}_$index$ext');
        index++;
      } while (await File(localPath).exists());
    }
    return localPath;
  }

  Future<String> saveReceivedFile(
    String conversationId,
    String fileName,
    List<int> bytes,
  ) async {
    _log.i('saveReceivedFile: conversation=$conversationId, file=$fileName, size=${bytes.length}');
    final dir = await _getConversationDir(conversationId);
    final localPath = await _uniquePath(dir.path, fileName);
    await File(localPath).writeAsBytes(bytes);
    _log.i('saveReceivedFile: saved to $localPath');
    return localPath;
  }

  Future<String> copyFileToConversation(
    String conversationId,
    String sourcePath,
  ) async {
    _log.i('copyFileToConversation: conversation=$conversationId, source=$sourcePath');
    final dir = await _getConversationDir(conversationId);
    final localPath = await _uniquePath(dir.path, p.basename(sourcePath));
    await File(sourcePath).copy(localPath);
    _log.i('copyFileToConversation: copied to $localPath');
    return localPath;
  }

  Future<List<int>> readFile(String path) async {
    _log.d('readFile: $path');
    return File(path).readAsBytes();
  }

  /// 重定位失效的媒体文件路径：iOS 重装/升级后应用容器 UUID 变化、
  /// 或桌面端换过自定义保存根目录时，DB 里的绝对路径会过期但文件还在。
  /// 按 <会话目录>/<文件名> 在当前文件根目录下重建，存在则返回新路径，
  /// 否则返回 null（文件确实丢失）。
  ///
  /// 目录名直接取自存量路径的父目录名（新路径已是清洗后的安全名），
  /// 因此新旧命名的文件都能按原目录名找回。
  Future<String?> relocateIfMissing(String storedPath) async {
    if (await File(storedPath).exists()) return storedPath;
    final conversationId = p.basename(p.dirname(storedPath));
    final fileName = p.basename(storedPath);
    if (conversationId.isEmpty || fileName.isEmpty) return null;
    final customRoot = await _settingsService.getFileSaveRoot();
    final candidate = customRoot != null
        ? p.join(customRoot, conversationId, fileName)
        : p.join(
            (await getApplicationDocumentsDirectory()).path,
            _filesDirName,
            conversationId,
            fileName,
          );
    if (candidate != storedPath && await File(candidate).exists()) {
      _log.i('relocateIfMissing: $storedPath -> $candidate');
      return candidate;
    }
    return null;
  }
}
