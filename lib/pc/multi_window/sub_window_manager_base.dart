import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/widgets.dart';

import 'window_event_channel.dart';
import 'window_kind.dart';

/// 已存在子窗口时再次请求展示的复用策略。
enum SubWindowReusePolicy {
  /// 仅置顶
  raiseOnly,

  /// 置顶前先发内容更新事件（图片预览换图）
  updateContent,

  /// 不复用：先关再开（通话，全局最多一个通话窗）
  recreate,
}

/// PC 主窗口侧子窗口管理器基类（裁剪自 flutter-chat 同名类，去掉 IM 依赖）：
/// 收敛 `_windowController`/`_windowReady`/`_handlersInstalled` 三字段、
/// create→setFrame→center→show 创建序列、ready/closed 事件处理、
/// WindowEventChannel handler 懒安装。
abstract class SubWindowManagerBase {
  // -------------------------------------------------------------- 子类钩子

  /// 子窗口标识，兼作 `<kind>.ready`/`<kind>.windowClosed` 事件前缀。
  String get windowKind;

  /// 创建参数 [kWindowKindKey] 的值；默认同 [windowKind]。
  String get creationWindowKind => windowKind;

  /// 创建参数的业务部分；[createAndShow] 会再注入 [kWindowKindKey]。
  Map<String, dynamic> createPayload();

  /// 首开窗口尺寸。
  Size initialWindowSize();

  /// 复用策略，见 [SubWindowReusePolicy]。
  SubWindowReusePolicy get reusePolicy;

  /// updateContent 策略下，置顶已有窗口前发内容更新事件。
  @protected
  Future<void> onReuseContent(WindowController controller) async {}

  /// 子窗口 ready 后的补发钩子。
  @protected
  Future<void> onSubWindowReady(int windowId) async {}

  /// 额外注册的 manager 侧事件 handler。
  @protected
  Map<String, Future<dynamic> Function(dynamic)> get managerHandlers =>
      const {};

  /// createWindow 成功后、setFrame 之前的钩子。
  @protected
  void onWindowCreated(WindowController controller) {}

  /// 窗口关闭状态清理后的钩子。
  @protected
  void onSubWindowClosed() {}

  // -------------------------------------------------------------- 基类状态

  WindowController? _windowController;
  bool _windowReady = false;
  bool _handlersInstalled = false;

  @protected
  WindowController? get windowController => _windowController;

  @protected
  bool get windowReady => _windowReady;

  int? get windowId => _windowController?.windowId;

  bool get isReady => _windowController != null && _windowReady;

  @protected
  void clearWindowState() {
    _windowController = null;
    _windowReady = false;
  }

  // -------------------------------------------------------------- 创建序列

  /// 统一创建序列：createPayload + 注入 kind → createWindow →
  /// setFrame → center → show。
  /// 必须先 center 再 show：插件创建的窗口初始位于屏幕原点，先 show 会在
  /// 角落闪现一帧后才跳到屏幕中央。
  @protected
  Future<WindowController> createAndShow() async {
    final payload = createPayload();
    payload[kWindowKindKey] = creationWindowKind;

    final WindowController created;
    try {
      created = await DesktopMultiWindow.createWindow(jsonEncode(payload));
    } catch (e) {
      debugPrint('$windowKind createWindow failed: $e');
      rethrow;
    }
    _windowController = created;
    _windowReady = false;
    onWindowCreated(created);

    final size = initialWindowSize();
    await created.setFrame(Rect.fromLTWH(0, 0, size.width, size.height));
    await created.center();
    await created.show();
    return created;
  }

  // -------------------------------------------------------------- 复用

  /// 校验记录中的子窗口是否还存在（以插件侧仍持有的窗口 id 为准）。
  /// 已经不存在就地清状态、走 [onSubWindowClosed] 并返回 false。
  ///
  /// 为什么需要：Linux 上 desktop_multi_window 在 GTK delete-event 里直接
  /// destroy，子窗口 Dart 收不到关闭事件，主窗口留着失效的 controller，
  /// 而对已销毁的 window id 调 show()/invoke() 在插件层是**静默成功**的，
  /// 表现为"子窗口关掉之后再也打不开"。
  @protected
  Future<bool> ensureWindowAlive() async {
    final controller = _windowController;
    if (controller == null) return false;
    final List<int> aliveIds;
    try {
      aliveIds = await DesktopMultiWindow.getAllSubWindowIds();
    } catch (e) {
      // 查不到就按存活处理，保持原有行为。
      debugPrint('$windowKind getAllSubWindowIds failed: $e');
      return true;
    }
    if (aliveIds.contains(controller.windowId)) return true;
    debugPrint(
        '$windowKind window ${controller.windowId} already destroyed, recreate');
    clearWindowState();
    onSubWindowClosed();
    return false;
  }

  /// 复用已存在窗口。返回 true 表示已处理完毕（不再创建新窗口）；
  /// 返回 false 表示窗口不存在或已失效，调用方继续走创建流程。
  @protected
  Future<bool> reuseExistingWindow() async {
    if (!await ensureWindowAlive()) return false;
    final controller = _windowController;
    if (controller == null) return false;
    if (reusePolicy == SubWindowReusePolicy.recreate) {
      try {
        await controller.close();
      } catch (e) {
        debugPrint('$windowKind close existing window failed: $e');
      }
      clearWindowState();
      onSubWindowClosed();
      return false;
    }
    try {
      if (reusePolicy == SubWindowReusePolicy.updateContent) {
        await onReuseContent(controller);
      }
      await controller.show();
    } catch (e) {
      debugPrint('$windowKind show existing window failed: $e');
      clearWindowState();
    }
    return _windowController != null;
  }

  // -------------------------------------------------------------- 事件

  /// 懒安装事件 handler（幂等）。
  @protected
  void installHandlers() {
    if (_handlersInstalled) return;
    _handlersInstalled = true;
    final channel = WindowEventChannel();
    registerManagerHandlers(channel);
    channel.listen();
  }

  /// 注册 ready/closed 与 [managerHandlers]。
  @protected
  void registerManagerHandlers(WindowEventChannel channel) {
    channel.register('$windowKind.ready', _handleReady);
    channel.register('$windowKind.windowClosed', _handleWindowClosed);
    managerHandlers.forEach(channel.register);
  }

  Future<dynamic> _handleReady(dynamic args) async {
    final windowId = args['windowId'] as int?;
    if (windowId == null || windowId != _windowController?.windowId) {
      return null;
    }
    _windowReady = true;
    await onSubWindowReady(windowId);
    return null;
  }

  Future<dynamic> _handleWindowClosed(dynamic args) async {
    // 主动关窗与系统关闭回调可能各发一次；快速重开时旧窗口迟到的
    // 关闭事件不能清掉新窗口的状态，按 windowId 过滤。
    final windowId = args['windowId'] as int?;
    if (windowId != null &&
        _windowController != null &&
        windowId != _windowController!.windowId) {
      return null;
    }
    clearWindowState();
    onSubWindowClosed();
    return null;
  }

  // -------------------------------------------------------------- 关闭

  /// 关闭子窗口（主窗口主动调用）。
  Future<void> close() async {
    final controller = _windowController;
    clearWindowState();
    if (controller != null) {
      try {
        await controller.close();
      } catch (e) {
        debugPrint('$windowKind close window failed: $e');
      }
    }
  }
}
