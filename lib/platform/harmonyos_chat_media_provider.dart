import 'dart:io';
import 'dart:ui';

import 'package:flutter_sound/flutter_sound.dart';
import 'package:logger/logger.dart' show Level;
import 'package:open_filex/open_filex.dart';

import '../utils/logger.dart';
import 'chat_media_provider.dart';

/// HarmonyOS NEXT 媒体/文件提供者实现
///
/// 基于 `flutter_sound` 实现录音/播放，图片/文件选择依赖鸿蒙版插件。
/// 当前使用 pub.dev 版 `flutter_sound` API；构建 HarmonyOS NEXT 时，需要在
/// `pubspec.yaml` 中将其切换为 openharmony-sig 的 ohos 版本：
///
/// ```yaml
/// dependencies:
///   flutter_sound:
///     git:
///       url: https://gitcode.com/openharmony-sig/flutter_sound.git
///       ref: br_v9.28.0_ohos
/// ```
///
/// 同时需要将 `file_picker`、`image_picker`、`path_provider`、`shared_preferences`、
/// `url_launcher`、`device_info_plus`、`package_info_plus` 切换为 openharmony-tpc
/// 的 ohos 适配版本，并在 ohos 工程的 `module.json5` 中声明麦克风、读写媒体等权限。
class HarmonyOSChatMediaProvider implements ChatMediaProvider {
  final _log = Logger('HarmonyOSChatMediaProvider');
  FlutterSoundRecorder? _recorder;
  FlutterSoundPlayer? _player;
  String? _recordPath;

  @override
  Future<String?> pickImageFromGallery() async {
    _log.w('pickImageFromGallery: not implemented for HarmonyOS NEXT yet');
    return null;
  }

  @override
  Future<String?> takePhoto() async {
    _log.w('takePhoto: not implemented for HarmonyOS NEXT yet');
    return null;
  }

  @override
  Future<PickedMedia?> pickFile() async {
    _log.w('pickFile: not implemented for HarmonyOS NEXT yet');
    return null;
  }

  @override
  Future<bool> startRecording() async {
    try {
      _recorder ??= FlutterSoundRecorder(logLevel: Level.warning);
      await _recorder!.openRecorder();

      final dir = Directory.systemTemp;
      final name = 'wflanchat_audio_${DateTime.now().millisecondsSinceEpoch}.aac';
      _recordPath = '${dir.path}/$name';

      await _recorder!.startRecorder(
        codec: Codec.aacADTS,
        sampleRate: 16000,
        numChannels: 1,
        toFile: _recordPath,
      );
      _log.i('startRecording: $_recordPath');
      return true;
    } catch (e) {
      _log.e('startRecording failed', e);
      return false;
    }
  }

  @override
  Future<String?> stopRecording() async {
    try {
      if (_recorder?.isRecording == true) {
        await _recorder!.stopRecorder();
      }
      await _recorder?.closeRecorder();
      _recorder = null;
      _log.i('stopRecording: $_recordPath');
      return _recordPath;
    } catch (e) {
      _log.e('stopRecording failed', e);
      return null;
    }
  }

  @override
  Future<void> cancelRecording() async {
    try {
      if (_recorder?.isRecording == true) {
        await _recorder!.stopRecorder();
      }
      await _recorder?.closeRecorder();
      _recorder = null;
      _recordPath = null;
      _log.i('cancelRecording');
    } catch (e) {
      _log.e('cancelRecording failed', e);
    }
  }

  @override
  Future<bool> playAudio(String path, {VoidCallback? onComplete}) async {
    try {
      await stopAudio();
      _player = FlutterSoundPlayer(logLevel: Level.error);
      await _player!.openPlayer();
      await _player!.startPlayer(
        fromURI: path,
        whenFinished: () {
          _log.i('playAudio completed: $path');
          onComplete?.call();
        },
      );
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
      final player = _player;
      if (player != null) {
        if (player.isPlaying) {
          await player.stopPlayer();
        }
        await player.closePlayer();
        _player = null;
        _log.i('stopAudio');
      }
    } catch (e) {
      _log.e('stopAudio failed', e);
    }
  }

  @override
  Future<String?> pickDirectory() async {
    // 鸿蒙端 file_picker 的 getDirectoryPath 支持未验证，先不提供
    _log.w('pickDirectory: not supported on ohos');
    return null;
  }

  @override
  Future<bool> openFile(String path) async {
    // 经 open_filex 调鸿蒙原生"用其他应用打开"。pub.dev 版 open_filex
    // 没有 ohos 实现，需在 pubspec 切换 openharmony-sig 的
    // fluttertpc_open_filex（见 pubspec.yaml dependency_overrides 注释区）；
    // 未切换时抛 MissingPluginException，捕获后按失败处理。
    try {
      final result = await OpenFilex.open(path);
      _log.i('openFile: $path -> ${result.type}');
      return result.type == ResultType.done;
    } catch (e) {
      _log.e('openFile failed: $path', e);
      return false;
    }
  }
}
