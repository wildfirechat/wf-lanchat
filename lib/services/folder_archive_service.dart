import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

/// 目录里的一条文件（相对路径统一用 `/` 分隔）
class FolderEntry {
  const FolderEntry({required this.path, required this.size});

  final String path;
  final int size;
}

/// 文件夹消息的目录遍历与解包（1:1 逐文件流式发送，不打包；
/// 群聊不支持发送文件夹，仅保留对旧版 zip/tar 文件夹消息的解包兼容）。
class FolderArchiveService {

  /// 递归列出目录内文件（不压缩、不读文件内容），按相对路径排序。
  Future<List<FolderEntry>> listFiles(String dirPath) async {
    final entries = <FolderEntry>[];
    await for (final entity in Directory(dirPath).list(recursive: true)) {
      if (entity is File) {
        final relative = p.relative(entity.path, from: dirPath);
        entries.add(FolderEntry(
          path: p.posix.joinAll(p.split(relative)),
          size: await entity.length(),
        ));
      }
    }
    entries.sort((a, b) => a.path.compareTo(b.path));
    return entries;
  }

  /// 解包 tar/zip（兼容旧版文件夹消息）到 [targetDir]。
  /// `extractArchiveToDisk` 自带 zip-slip 防护。
  Future<List<File>> extract(String archivePath, String targetDir) async {
    final bytes = await File(archivePath).readAsBytes();
    final Archive archive = _isZip(bytes)
        ? ZipDecoder().decodeBytes(bytes)
        : TarDecoder().decodeBytes(bytes);
    await extractArchiveToDisk(archive, targetDir);
    final files = <File>[];
    await for (final entity in Directory(targetDir).list(recursive: true)) {
      if (entity is File) files.add(entity);
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  static bool _isZip(Uint8List bytes) =>
      bytes.length >= 2 && bytes[0] == 0x50 && bytes[1] == 0x4b;

  /// 解包目标目录：与归档同目录下的 `<文件夹名>_files`，已存在则复用。
  Future<String> ensureExtracted(String archivePath, String folderName) async {
    final safeName = _safeName(folderName);
    final targetDir = p.join(File(archivePath).parent.path, '${safeName}_files');
    if (!await Directory(targetDir).exists()) {
      await extract(archivePath, targetDir);
    }
    return targetDir;
  }

  static String _safeName(String name) {
    final sanitized = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_');
    final trimmed = sanitized.replaceAll(RegExp(r'[ .]+$'), '');
    return trimmed.isEmpty ? 'folder' : trimmed;
  }
}
