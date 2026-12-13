import 'dart:ui';

/// 媒体/文件操作提供者接口
///
/// 抽象图片选择、文件选择、语音录制/播放、文件打开等平台能力，便于在不同平台
///（尤其是 HarmonyOS NEXT）注入不同实现。
abstract class ChatMediaProvider {
  /// 从相册/图库选择图片，返回文件路径
  Future<String?> pickImageFromGallery();

  /// 拍照，返回文件路径
  Future<String?> takePhoto();

  /// 选择任意文件
  Future<PickedMedia?> pickFile();

  /// 选择目录（桌面端"发送文件夹"用），返回目录路径；
  /// 不支持的平台返回 null
  Future<String?> pickDirectory();

  /// 开始录音，返回是否成功
  Future<bool> startRecording();

  /// 停止录音，返回录音文件路径
  Future<String?> stopRecording();

  /// 取消录音
  Future<void> cancelRecording();

  /// 播放本地音频文件
  ///
  /// [onComplete] 播放完成或出错停止时回调。
  Future<bool> playAudio(String path, {VoidCallback? onComplete});

  /// 停止当前音频播放
  Future<void> stopAudio();

  /// 使用系统应用打开本地文件
  Future<bool> openFile(String path);
}

class PickedMedia {
  final String path;
  final String name;
  final int size;

  PickedMedia({required this.path, required this.name, required this.size});
}
