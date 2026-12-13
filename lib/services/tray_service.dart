import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:menu_base/menu_base.dart' as mb;
import 'package:tray_manager/tray_manager.dart' as tm;
import 'package:window_manager/window_manager.dart';

import '../l10n/service_strings.dart';
import '../utils/logger.dart';
import 'app_visibility_service.dart';
import 'settings_service.dart';

/// 桌面端系统托盘管理（参考 flutter-chat 的 PCTrayManager 精简版）：
/// - 托盘图标 + 右键菜单（显示窗口/退出），左键点击显示窗口
/// - 未读数展示：macOS 在图标旁显示数字（title），全平台更新 tooltip
/// - 点关闭按钮最小化到托盘而不是退出，托盘菜单里的"退出"才真正退出
class TrayService with WindowListener {
  TrayService._();

  static final TrayService instance = TrayService._();

  final _log = Logger('TrayService');
  static const _iconPath = 'assets/tray_icon.png';
  static const _iconPathWindows = 'assets/tray_icon.ico';

  bool _initialized = false;
  int _unreadCount = 0;
  tm.TrayListener? _listener;

  static bool get isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// 初始化托盘，应在窗口显示后调用
  Future<void> init() async {
    if (_initialized || !isDesktop) return;
    try {
      final iconPath = await _resolveIconPath();
      await tm.trayManager.setIcon(iconPath);
      // Linux 版 tray_manager 0.2.4 没有实现 setToolTip，捕获并继续。
      try {
        await tm.trayManager.setToolTip(trService('appTitle'));
      } catch (e) {
        _log.w('setToolTip not supported on this platform: $e');
      }
      await _setupMenu();
      _listener = _TrayListener();
      tm.trayManager.addListener(_listener!);
      // 关窗行为（托盘常驻/直接退出）按设置生效
      windowManager.addListener(this);
      _log.i('tray: calling applyCloseBehavior...');
      await applyCloseBehavior();
      _log.i('tray: applyCloseBehavior done');
      _initialized = true;
      _log.i('tray initialized');
    } catch (e, st) {
      _log.e('tray init failed', e, st);
      print('TrayService.init error: $e');
    }
  }

  /// tray_manager 的 Linux/Windows 原生实现都需要磁盘上的绝对路径：
  /// Windows 用 .ico，Linux 用 .png。这里把 flutter_assets 里的图标解到临时目录。
  Future<String> _resolveIconPath() async {
    if (Platform.isWindows) {
      final data = await rootBundle.load(_iconPathWindows);
      final file = File(
          '${Directory.systemTemp.path}${Platform.pathSeparator}wflanchat_tray_icon.ico');
      await file.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      return file.path;
    }
    // Linux / macOS：用 PNG 图标，同样解到临时目录避免 asset 相对路径不识别。
    final data = await rootBundle.load(_iconPath);
    final file = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}wflanchat_tray_icon.png');
    await file.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
    return file.path;
  }

  Future<void> _setupMenu() async {
    await tm.trayManager.setContextMenu(
      mb.Menu(items: [
        mb.MenuItem(label: trService('trayShow'), onClick: (_) => showWindow()),
        mb.MenuItem.separator(),
        mb.MenuItem(label: trService('trayQuit'), onClick: (_) => quit()),
      ]),
    );
  }

  String _tooltipText() => _unreadCount > 0
      ? '${trService('appTitle')}: '
          '${trService('trayUnreadMessages', {'count': '$_unreadCount'})}'
      : trService('appTitle');

  /// 语言切换后刷新托盘菜单与 tooltip（原生组件，不随 Flutter UI 重建）
  Future<void> refreshLocale() async {
    if (!_initialized) return;
    try {
      await tm.trayManager.setToolTip(_tooltipText());
      await _setupMenu();
    } catch (e) {
      _log.w('refreshLocale failed: $e');
    }
  }

  Future<void> showWindow() async {
    // Linux 上 close-to-tray 用 minimize + skipTaskbar 实现，
    // 窗口处于 iconified 状态时 window_manager 的 show() 不一定能正确恢复，
    // 因此先恢复窗口、再显示、最后聚焦。
    if (Platform.isLinux) {
      await windowManager.setSkipTaskbar(false);
      await windowManager.restore();
      // 兜底：通过原生通道显式 deiconify + present 主窗口。
      await const MethodChannel('wflanchat/app').invokeMethod('showMainWindow');
    }
    await windowManager.show();
    await windowManager.focus();
    AppVisibilityService.instance.setForeground(true);
  }

  /// 托盘菜单"退出"：销毁托盘后经原生通道显式结束进程
  ///（applicationShouldTerminateAfterLastWindowClosed 已为 false，
  /// 关窗不再触发退出，必须显式 terminate）
  Future<void> quit() async {
    await windowManager.setPreventClose(false);
    await destroy();
    await const MethodChannel('wflanchat/app').invokeMethod('terminateApp');
  }

  /// 更新未读数：macOS 在托盘图标旁显示数字，全平台更新 tooltip
  Future<void> updateUnreadCount(int count) async {
    if (!_initialized || count == _unreadCount) return;
    _unreadCount = count;
    try {
      if (Platform.isMacOS) {
        await tm.trayManager.setTitle(count > 0 ? '$count' : '');
      }
      await tm.trayManager.setToolTip(_tooltipText());
    } catch (e) {
      _log.w('updateUnreadCount failed: $e');
    }
  }


  /// 关窗行为按设置生效：托盘常驻时拦截关闭（Windows/Linux），
  /// 并同步给 macOS 原生侧（自定义交通灯按钮的行为开关）
  Future<void> applyCloseBehavior() async {
    try {
      final closeToTray = await SettingsService().getCloseToTray();
      _log.i('tray: closeToTray setting=$closeToTray');
      if (Platform.isLinux) {
        // Linux 下当前 window_manager + Flutter 3.44 关闭窗口会崩溃，
        // 暂时强制 close-to-tray，后续再研究干净退出路径。
        _log.i('tray: Linux force setPreventClose(true)');
        await windowManager.setPreventClose(true);
      } else {
        await windowManager.setPreventClose(closeToTray);
      }
      if (Platform.isMacOS) {
        await const MethodChannel('wflanchat/app')
            .invokeMethod('setCloseToTray', closeToTray);
      }
    } catch (e, st) {
      _log.e('applyCloseBehavior failed', e, st);
      rethrow;
    }
  }

  /// 窗口关闭被拦截（setPreventClose）：隐藏到托盘
  /// Linux 上避开 window_manager.hide() 触发的视图 unmap，
  /// 改用 minimize + skipTaskbar，避免 FlutterEngineRemoveView 崩溃。
  @override
  void onWindowClose() async {
    // 先把状态切到后台：关窗动画期间到达的消息也应记未读并通知
    AppVisibilityService.instance.setForeground(false);
    try {
      if (Platform.isLinux) {
        await windowManager.setSkipTaskbar(true);
        await windowManager.minimize();
      } else {
        await windowManager.hide();
      }
    } catch (e) {
      _log.e('onWindowClose failed', e);
    }
  }

  @override
  void onWindowFocus() {
    AppVisibilityService.instance.setForeground(true);
  }

  @override
  void onWindowBlur() {
    AppVisibilityService.instance.setForeground(false);
  }

  @override
  void onWindowMinimize() {
    AppVisibilityService.instance.setForeground(false);
  }

  /// 销毁托盘，应用退出前调用
  Future<void> destroy() async {
    if (!_initialized) return;
    windowManager.removeListener(this);
    if (_listener != null) {
      tm.trayManager.removeListener(_listener!);
      _listener = null;
    }
    await tm.trayManager.destroy();
    _initialized = false;
  }
}

class _TrayListener extends tm.TrayListener {
  @override
  void onTrayIconMouseDown() {
    print('_TrayListener.onTrayIconMouseDown');
    TrayService.instance.showWindow();
  }

  @override
  void onTrayIconRightMouseDown() {
    print('_TrayListener.onTrayIconRightMouseDown');
    tm.trayManager.popUpContextMenu();
  }
}
