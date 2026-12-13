/// 权限提供者接口
///
/// 抽象麦克风、相机、相册、存储等运行时权限申请，便于在不同平台注入不同实现。
abstract class ChatPermissionProvider {
  /// 请求麦克风权限（录音）
  Future<bool> requestMicrophone();

  /// 请求相机权限（拍照）
  Future<bool> requestCamera();

  /// 请求相册/照片权限
  Future<bool> requestPhotos();

  /// 请求存储权限（文件读写）
  Future<bool> requestStorage();
}
