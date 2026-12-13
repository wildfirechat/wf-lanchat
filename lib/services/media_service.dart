import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../platform/chat_media_provider.dart';
import '../platform/platform_chat_media_provider.dart';
import '../utils/logger.dart';

export '../platform/chat_media_provider.dart' show PickedMedia;

// 兼容旧命名，便于现有调用方平滑迁移。
typedef PickedFile = PickedMedia;

/// 媒体/文件操作抽象
///
/// 业务层统一通过此类访问图片/文件选择、语音录制/播放、文件打开等平台能力。
/// 实际实现由 [ChatMediaProvider] 根据平台注入，便于适配 HarmonyOS NEXT。
class MediaService {
  final _log = Logger('MediaService');
  final ChatMediaProvider _provider;

  MediaService() : _provider = createPlatformChatMediaProvider();

  Future<String?> pickImageFromGallery() async {
    final path = await _provider.pickImageFromGallery();
    _log.i('pickImageFromGallery result: $path');
    return path;
  }

  Future<String?> takePhoto() async {
    final path = await _provider.takePhoto();
    _log.i('takePhoto result: $path');
    return path;
  }

  Future<PickedMedia?> pickFile() async {
    final file = await _provider.pickFile();
    _log.i('pickFile result: ${file?.name}');
    return file;
  }

  /// 选择目录（桌面端"发送文件夹"用），不支持的平台返回 null
  Future<String?> pickDirectory() async {
    final path = await _provider.pickDirectory();
    _log.i('pickDirectory result: $path');
    return path;
  }

  /// 递归展开目录为文件路径列表（仅文件，不含目录本身；
  /// 无法访问的项跳过）。"发送文件夹"= 平铺逐文件发送。
  Future<List<String>> expandDirectoryToFiles(String dirPath) async {
    final result = <String>[];
    try {
      await for (final entity in Directory(dirPath).list(recursive: true)) {
        if (entity is File) result.add(entity.path);
      }
    } catch (e) {
      _log.e('expandDirectoryToFiles failed: $dirPath', e);
    }
    return result;
  }

  Future<bool> startRecording() async {
    final ok = await _provider.startRecording();
    _log.i('startRecording result: $ok');
    return ok;
  }

  Future<String?> stopRecording() async {
    final path = await _provider.stopRecording();
    _log.i('stopRecording result: $path');
    return path;
  }

  Future<void> cancelRecording() async {
    await _provider.cancelRecording();
    _log.i('cancelRecording');
  }

  Future<bool> playAudio(String path, {void Function()? onComplete}) async {
    final ok = await _provider.playAudio(path, onComplete: onComplete);
    _log.i('playAudio result: $ok');
    return ok;
  }

  Future<void> stopAudio() async {
    await _provider.stopAudio();
    _log.i('stopAudio');
  }

  Future<bool> openFile(String path) async {
    final ok = await _provider.openFile(path);
    _log.i('openFile result: $ok');
    return ok;
  }

  /// 桌面端在文件管理器中打开文件所在目录并选中文件：
  /// macOS `open -R`；Windows `explorer /select,`；Linux `xdg-open` 目录
  ///（Linux 无统一的"选中文件"接口，只打开目录）。非桌面端返回 false。
  Future<bool> revealFileInFolder(String path) async {
    try {
      if (Platform.isMacOS) {
        final r = await Process.run('open', ['-R', path]);
        _log.i('revealFileInFolder(macOS): exit=${r.exitCode}');
        return r.exitCode == 0;
      }
      if (Platform.isWindows) {
        // explorer 退出码不可靠（成功也常返回 1），进程能启动即视为成功
        await Process.start('explorer', ['/select,$path']);
        _log.i('revealFileInFolder(Windows): $path');
        return true;
      }
      if (Platform.isLinux) {
        final r = await Process.run('xdg-open', [File(path).parent.path]);
        _log.i('revealFileInFolder(Linux): exit=${r.exitCode}');
        return r.exitCode == 0;
      }
      return false;
    } catch (e) {
      _log.e('revealFileInFolder failed: $path', e);
      return false;
    }
  }

  /// 在系统文件管理器中打开一个目录（文件夹消息点击用）。
  /// 移动端没有可用的"打开目录"能力，返回 false 由调用方降级处理。
  Future<bool> openDirectory(String path) async {
    try {
      if (!await Directory(path).exists()) {
        _log.w('openDirectory: not found $path');
        return false;
      }
      if (Platform.isMacOS) {
        final r = await Process.run('open', [path]);
        _log.i('openDirectory(macOS): exit=${r.exitCode}');
        return r.exitCode == 0;
      }
      if (Platform.isWindows) {
        // explorer 成功也可能返回 1，进程能启动即视为成功
        await Process.start('explorer', [path]);
        _log.i('openDirectory(Windows): $path');
        return true;
      }
      if (Platform.isLinux) {
        final r = await Process.run('xdg-open', [path]);
        _log.i('openDirectory(Linux): exit=${r.exitCode}');
        return r.exitCode == 0;
      }
      return false;
    } catch (e) {
      _log.e('openDirectory failed: $path', e);
      return false;
    }
  }

  /// 压缩图片，返回压缩后的临时文件路径
  ///
  /// [maxDimension] 长边最大像素，默认 1920；[quality] JPEG 质量，默认 85。
  Future<String?> compressImage(
    String path, {
    int maxDimension = 1920,
    int quality = 85,
  }) async {
    try {
      final file = File(path);
      if (!await file.exists()) {
        _log.w('compressImage: file not found $path');
        return null;
      }

      final bytes = await file.readAsBytes();
      var image = img.decodeImage(Uint8List.fromList(bytes));
      if (image == null) {
        _log.w('compressImage: decode failed $path');
        return null;
      }

      final longest = image.width > image.height ? image.width : image.height;
      if (longest > maxDimension) {
        final ratio = maxDimension / longest;
        image = img.copyResize(
          image,
          width: (image.width * ratio).round(),
          height: (image.height * ratio).round(),
        );
      }

      final encoded = img.encodeJpg(image, quality: quality);
      final dir = Directory.systemTemp;
      final name = 'wflanchat_compressed_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final outPath = '${dir.path}/$name';
      await File(outPath).writeAsBytes(encoded);
      _log.i('compressImage: $path -> $outPath, ${encoded.length} bytes');
      return outPath;
    } catch (e) {
      _log.e('compressImage failed: $path', e);
      return null;
    }
  }

  /// 压缩头像：中心裁方 + 缩放到 256px + JPEG，返回临时文件路径。
  /// 256px 对头像展示（最大 40px 逻辑像素 @3x 也够用），单张通常 10~40KB。
  Future<String?> compressAvatar(String path, {int size = 256}) async {
    try {
      final file = File(path);
      if (!await file.exists()) {
        _log.w('compressAvatar: file not found $path');
        return null;
      }

      final bytes = await file.readAsBytes();
      final image = img.decodeImage(Uint8List.fromList(bytes));
      if (image == null) {
        _log.w('compressAvatar: decode failed $path');
        return null;
      }

      final square = img.copyResizeCropSquare(image, size: size);
      final encoded = img.encodeJpg(square, quality: 85);
      final outPath =
          '${Directory.systemTemp.path}/wflanchat_avatar_${DateTime.now().millisecondsSinceEpoch}.jpg';
      await File(outPath).writeAsBytes(encoded);
      _log.i('compressAvatar: $path -> $outPath, ${encoded.length} bytes');
      return outPath;
    } catch (e) {
      _log.e('compressAvatar failed: $path', e);
      return null;
    }
  }
}
