import 'dart:async';
import 'dart:io';

import 'package:window_manager/window_manager.dart';

import '../utils/logger.dart';

/// 桌面端单实例服务
///
/// 用 loopback TCP 端口做实例锁：首个实例绑定端口成功并成为"主实例"，
/// 监听后续实例的激活请求；后续实例绑定失败则说明已有实例在运行，
/// 向主实例发一条 "show" 消息（主实例收到后显示并聚焦窗口），然后退出。
///
/// 相比文件锁，socket 既是锁又是激活通道，Windows / Linux / macOS 行为一致。
/// 移动端（Android / iOS / HarmonyOS）不限制多开，直接返回 true。
class SingleInstanceService {
  static final _log = Logger('SingleInstanceService');

  /// 应用专用的单实例端口（loopback，勿与其他常用端口冲突）。
  static const _port = 39317;

  static ServerSocket? _server;

  static bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// 尝试成为主实例。
  ///
  /// 返回 `true` 表示本进程是唯一实例，可以继续启动；
  /// 返回 `false` 表示已有实例在运行（已通知它显示窗口），调用方应直接退出。
  static Future<bool> ensureSingleInstance() async {
    if (!_isDesktop) return true;

    try {
      final server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        _port,
      );
      _server = server;
      server.listen(_handleConnection);
      _log.i('ensureSingleInstance: primary instance (port $_port)');
      return true;
    } on SocketException {
      _log.i('ensureSingleInstance: another instance is running, activating it');
      await _requestActivation();
      return false;
    } catch (e) {
      _log.e('ensureSingleInstance failed', e);
      return false;
    }
  }

  /// 主实例处理后续实例的激活请求：显示并聚焦主窗口
  static void _handleConnection(Socket socket) {
    socket.listen(
      (_) {
        unawaited(_activateWindow());
        socket.destroy();
      },
      onError: (_) => socket.destroy(),
      onDone: () => socket.destroy(),
    );
  }

  static Future<void> _activateWindow() async {
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (e) {
      _log.w('activate window failed: $e');
    }
  }

  /// 后续实例：请主实例把窗口显示出来
  static Future<void> _requestActivation() async {
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        _port,
      );
      socket.write('show');
      await socket.flush();
      await socket.close();
    } catch (e) {
      _log.w('request activation failed: $e');
    }
  }

  /// 释放实例锁（进程退出时系统也会自动回收）
  static Future<void> release() async {
    await _server?.close();
    _server = null;
  }
}
