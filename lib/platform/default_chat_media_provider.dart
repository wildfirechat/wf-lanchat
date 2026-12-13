import 'dart:io';
import 'dart:ui';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:open_filex/open_filex.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/logger.dart';
import 'chat_media_provider.dart';
import 'chat_permission_provider.dart';
import 'platform_chat_permission_provider.dart';

/// 默认媒体/文件提供者实现
///
/// 使用 pub.dev 上的官方/社区插件，支持 Android / iOS / Windows / macOS / Linux。
class DefaultChatMediaProvider implements ChatMediaProvider {
  final _log = Logger('DefaultChatMediaProvider');
  final ImagePicker _imagePicker = ImagePicker();
  final AudioRecorder _audioRecorder = AudioRecorder();
  final ChatPermissionProvider _permissionProvider;
  AudioPlayer? _audioPlayer;

  DefaultChatMediaProvider()
      : _permissionProvider = createPlatformChatPermissionProvider();

  @override
  Future<String?> pickImageFromGallery() async {
    if (!await _permissionProvider.requestPhotos()) {
      _log.w('pickImageFromGallery: no photos permission');
      return null;
    }
    try {
      final xFile = await _imagePicker.pickImage(source: ImageSource.gallery);
      _log.i('pickImageFromGallery: ${xFile?.path}');
      return xFile?.path;
    } catch (e) {
      _log.e('pickImageFromGallery failed', e);
      return null;
    }
  }

  @override
  Future<String?> takePhoto() async {
    if (!await _permissionProvider.requestCamera()) {
      _log.w('takePhoto: no camera permission');
      return null;
    }
    try {
      final xFile = await _imagePicker.pickImage(source: ImageSource.camera);
      _log.i('takePhoto: ${xFile?.path}');
      return xFile?.path;
    } catch (e) {
      _log.e('takePhoto failed', e);
      return null;
    }
  }

  @override
  Future<PickedMedia?> pickFile() async {
    if (!await _permissionProvider.requestStorage()) {
      _log.w('pickFile: no storage permission');
      return null;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
        withData: false,
        withReadStream: false,
      );
      if (result == null || result.files.isEmpty) return null;

      final file = result.files.first;
      _log.i('pickFile: ${file.name}, size=${file.size}');
      return PickedMedia(
        path: file.path!,
        name: file.name,
        size: file.size,
      );
    } catch (e) {
      _log.e('pickFile failed', e);
      return null;
    }
  }

  @override
  Future<String?> pickDirectory() async {
    try {
      final path = await FilePicker.platform.getDirectoryPath();
      _log.i('pickDirectory: $path');
      return path;
    } catch (e) {
      _log.e('pickDirectory failed', e);
      return null;
    }
  }

  @override
  Future<bool> startRecording() async {
    if (!await _permissionProvider.requestMicrophone()) {
      _log.w('startRecording: no microphone permission');
      return false;
    }
    try {
      final hasPermission = await _audioRecorder.hasPermission();
      if (!hasPermission) {
        _log.w('startRecording: record plugin reports no permission');
        return false;
      }

      final config = RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 128000,
        sampleRate: 44100,
      );
      final path = await _getTempAudioPath();
      await _audioRecorder.start(config, path: path);
      _log.i('startRecording: $path');
      return true;
    } catch (e) {
      _log.e('startRecording failed', e);
      return false;
    }
  }

  @override
  Future<String?> stopRecording() async {
    try {
      final path = await _audioRecorder.stop();
      _log.i('stopRecording: $path');
      return path;
    } catch (e) {
      _log.e('stopRecording failed', e);
      return null;
    }
  }

  @override
  Future<void> cancelRecording() async {
    try {
      await _audioRecorder.stop();
      _log.i('cancelRecording');
    } catch (e) {
      _log.e('cancelRecording failed', e);
    }
  }

  @override
  Future<bool> playAudio(String path, {VoidCallback? onComplete}) async {
    try {
      await stopAudio();
      final player = AudioPlayer();
      _audioPlayer = player;
      player.onPlayerComplete.listen((_) {
        _log.i('playAudio completed: $path');
        onComplete?.call();
      });
      player.onPlayerStateChanged.listen((state) {
        if (state == PlayerState.stopped || state == PlayerState.completed) {
          // onComplete 已由 onPlayerComplete 处理
        }
      });
      await player.play(DeviceFileSource(path));
      _log.i('playAudio started: $path');
      return true;
    } catch (e) {
      _log.e('playAudio failed: $path', e);
      onComplete?.call();
      return false;
    }
  }

  @override
  Future<void> stopAudio() async {
    try {
      final player = _audioPlayer;
      if (player != null) {
        await player.stop();
        await player.dispose();
        _audioPlayer = null;
        _log.i('stopAudio');
      }
    } catch (e) {
      _log.e('stopAudio failed', e);
    }
  }

  @override
  Future<bool> openFile(String path) async {
    // 移动端用 open_filex：iOS 的 UIDocumentInteractionController 自带
    // QuickLook 可预览 docx 等办公文档，Android 走 FileProvider + Intent
    //（url_launcher 的 file:// 在 iOS 不可用、Android 7+ 会抛异常）。
    // 桌面端 file:// launch 正常，保持原路径。
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final result = await OpenFilex.open(path);
        _log.i('openFile(mobile): $path -> ${result.type}');
        // 只有成功打开才算成功；没有能处理的应用返回 false，
        // 让调用方提示"无法打开文件"
        return result.type == ResultType.done;
      } catch (e) {
        _log.e('openFile(mobile) failed: $path', e);
        return false;
      }
    }
    try {
      final uri = Uri.file(path);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        _log.i('openFile: $path');
        return true;
      } else {
        _log.w('openFile: cannot launch $path');
        return false;
      }
    } catch (e) {
      _log.e('openFile failed: $path', e);
      return false;
    }
  }

  Future<String> _getTempAudioPath() async {
    final dir = Directory.systemTemp;
    final name = 'wflanchat_audio_${DateTime.now().millisecondsSinceEpoch}.m4a';
    return '${dir.path}/$name';
  }
}
