import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

import '../utils/logger.dart';

/// 应用是否处于"用户正在看"的前台状态。
///
/// 消息未读与通知不能只看"当前打开了哪个会话"：
/// - PC 端关闭窗口到托盘后，聊天页 widget 仍然挂在树上，
///   `_currentConversationId` 不会变；
/// - 最小化、切到别的应用，窗口也在但用户看不到；
/// - 移动端退后台同理。
///
/// 因此把"窗口可见 + 未最小化 + 有焦点 / 应用 resumed"统一收敛到这里，
/// ChatService 在决定"记未读 + 发通知"之前读取 [isForeground]。
class AppVisibilityService {
  AppVisibilityService._();

  static final AppVisibilityService instance = AppVisibilityService._();

  static bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  final _log = Logger('AppVisibilityService');
  final _foregroundController = StreamController<bool>.broadcast();

  bool _foreground = true;
  Future<void>? _refreshInFlight;

  bool get isForeground => _foreground;

  /// 前台状态变化流：true 表示窗口重新回到用户可见/可交互状态
  Stream<bool> get foregroundStream => _foregroundController.stream;

  /// 由窗口事件/生命周期直接写入状态
  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    _log.d('foreground=$foreground');
    if (!_foregroundController.isClosed) {
      _foregroundController.add(foreground);
    }
  }

  /// 从 window_manager 读取真实窗口状态。
  ///
  /// 事件可能漏掉（例如 macOS 自定义交通灯直接 orderOut、Linux iconify、
  /// 系统最小化动画期间），在收到消息做判断前主动刷新一次最可靠。
  /// 查询失败时保持原状态，避免把前台误判成后台导致重复通知。
  Future<void> refreshDesktop() async {
    if (!_isDesktop) return;
    final inFlight = _refreshInFlight;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final future = _refreshDesktopInner();
    _refreshInFlight = future;
    try {
      await future;
    } finally {
      _refreshInFlight = null;
    }
  }

  Future<void> _refreshDesktopInner() async {
    try {
      final results = await Future.wait<bool>([
        windowManager.isVisible(),
        windowManager.isMinimized(),
        windowManager.isFocused(),
      ]);
      final visible = results[0];
      final minimized = results[1];
      final focused = results[2];
      setForeground(visible && !minimized && focused);
    } catch (e) {
      _log.w('refreshDesktop failed: $e');
    }
  }

  /// 移动端生命周期映射。inactive 多为系统弹窗/下拉通知栏，不直接算后台；
  /// hidden/paused 才是真正离开应用。
  void onLifecycleState(AppLifecycleState state) {
    if (_isDesktop) return;
    switch (state) {
      case AppLifecycleState.resumed:
        setForeground(true);
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        setForeground(false);
      case AppLifecycleState.inactive:
        break;
    }
  }

  Future<void> dispose() async {
    await _foregroundController.close();
  }
}
