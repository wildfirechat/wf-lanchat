import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../l10n/service_strings.dart';
import '../utils/logger.dart';

final _log = Logger('ScreenshotService');

/// 截图结果
class ScreenshotResult {
  /// 截图保存路径；成功时非空
  final String? path;

  /// 失败原因；失败时非空。用户取消时 error 为 null。
  final String? error;

  bool get success => path != null;

  ScreenshotResult._({this.path, this.error});

  factory ScreenshotResult.success(String path) => ScreenshotResult._(path: path);

  factory ScreenshotResult.failure(String error) => ScreenshotResult._(error: error);
}

/// 桌面端截图。macOS 走原生 ScreenCaptureKit（wflanchat/screenshot 通道，
/// 见 Runner/Screenshot/；部署目标 macOS 15.0+，能力始终可用）。
/// Windows / Linux 调用独立的 flameshot 进程。
class ScreenshotService {
  static const MethodChannel _channel = MethodChannel('wflanchat/screenshot');

  static String? _toolDir;

  /// 当前平台是否具备截图能力。
  static Future<bool> get isAvailable async {
    // macOS 的 ScreenCaptureKit 是系统能力（部署目标 15.0+），始终可用
    if (Platform.isMacOS) return true;
    final bin = await _resolveBinaryPath();
    final available = bin != null && File(bin).existsSync();
    if (!available) {
      _log.w('flameshot binary not found: $bin');
    }
    return available;
  }

  /// 截图，返回 [ScreenshotResult]。用户取消时 path 与 error 均为 null。
  ///
  /// [hideWindow] 为 true（"隐藏窗口截图"）时：
  /// - macOS：ScreenCaptureKit 截图时排除本 App 全部窗口（无需真的隐藏窗口）；
  /// - Windows/Linux：截图期间隐藏主窗口，截完恢复；为 false 时窗口可入镜。
  static Future<ScreenshotResult> captureToFile({bool hideWindow = false}) async {
    if (Platform.isMacOS) {
      return _captureMacOS(excludeSelf: hideWindow);
    }
    return _captureViaFlameshot(hideWindow: hideWindow);
  }

  /// macOS：经 wflanchat/screenshot 通道调用原生 ScreenCaptureKit 截图。
  /// [excludeSelf] 为 true 时原生侧排除本 App 全部窗口（隐藏窗口截图）。
  static Future<ScreenshotResult> _captureMacOS({bool excludeSelf = false}) async {
    try {
      final result = await _channel
          .invokeMethod<Map>('capture', {'excludeSelf': excludeSelf});
      if (result == null) return ScreenshotResult._();
      if (result['path'] is String) {
        _log.i('screenshot saved (SCK): ${result['path']}');
        return ScreenshotResult.success(result['path'] as String);
      }
      final error = result['error'] as String?;
      if (error != null) {
        return ScreenshotResult.failure(error);
      }
      // cancelled
      return ScreenshotResult._();
    } on PlatformException catch (e) {
      return ScreenshotResult.failure(
          trService('screenshotError', {'error': '${e.message ?? e}'}));
    }
  }

  /// Windows / Linux：调用 flameshot GUI，返回 [ScreenshotResult]。
  /// [hideWindow] 为 true 时截图前隐藏主窗口、完成后恢复；为 false 时
  /// 保持窗口可见（普通截图，窗口可入镜）。用户取消返回 path/error 均为 null。
  static Future<ScreenshotResult> _captureViaFlameshot({
    required bool hideWindow,
  }) async {
    final tmpDir = Directory.systemTemp;
    final out = p.join(
      tmpDir.path,
      'wflanchat_shot_${DateTime.now().millisecondsSinceEpoch}.png',
    );

    var windowHidden = false;
    if (hideWindow) {
      await _hideWindow();
      windowHidden = true;
    }
    try {
      _log.i('launch flameshot gui -> $out (hideWindow=$hideWindow)');
      final result = await _runFlameshot(
        subcommand: 'gui',
        args: ['--path', out],
      );

      // flameshot 退出码：
      // 0 = 截图成功；2 = 用户取消/中断；其他 = 异常。
      if (result.exitCode == 2) {
        _log.i('screenshot cancelled by user');
        return ScreenshotResult._();
      }

      if (result.exitCode != 0) {
        final err = _extractError(result);
        _log.e('screenshot failed: $err');
        return ScreenshotResult.failure(
            trService('screenshotFailed', {'error': err}));
      }

      final file = File(out);
      if (await file.exists()) {
        _log.i('screenshot saved: $out');
        return ScreenshotResult.success(out);
      }

      _log.w('screenshot exited 0 but file missing: $out');
      return ScreenshotResult._();
    } on ProcessException catch (e) {
      _log.e('cannot launch flameshot', e);
      return ScreenshotResult.failure(
          trService('screenshotLaunchFailed', {'error': '$e'}));
    } catch (e) {
      _log.e('screenshot exception', e);
      return ScreenshotResult.failure(
          trService('screenshotError', {'error': '$e'}));
    } finally {
      if (windowHidden) {
        await _showWindow();
      }
    }
  }

  /// 运行 flameshot。
  /// macOS 直接调用 .app 包里的二进制；Windows / Linux 直接调用二进制。
  static Future<ProcessResult> _runFlameshot({
    required String subcommand,
    required List<String> args,
  }) async {
    final bin = await _resolveBinaryPath();
    if (bin == null || !File(bin).existsSync()) {
      return ProcessResult(-1, -1, '', 'flameshot binary not found');
    }

    return Process.run(
      bin,
      [subcommand, ...args],
      workingDirectory: _toolDir,
      environment: Platform.isMacOS ? null : _toolEnv,
      runInShell: false,
    );
  }

  static Future<String?> _resolveBinaryPath() async {
    final exeDir = File(Platform.resolvedExecutable).parent.path;

    if (Platform.isWindows) {
      _toolDir = p.join(exeDir, 'flameshot');
      return p.join(_toolDir!, 'flameshot.exe');
    }

    if (Platform.isLinux) {
      final arch = _linuxArch();
      if (arch == null) return null;
      // 打包产物是 `flameshot.AppImage --appimage-extract` 的原始树，
      // bin/ 下的 qt.conf 靠与 plugins/ 的兄弟关系定位 Qt 平台插件，
      // _toolDir 必须指到 bin/，不能拍平。
      _toolDir = p.join(exeDir, 'flameshot', arch, 'bin');
      return p.join(_toolDir!, 'flameshot');
    }

    return null;
  }

  /// 把 Dart 的 [Abi] 映射到常用的 Linux 架构目录名。
  static String? _linuxArch() {
    switch (Abi.current()) {
      case Abi.linuxX64:
        return 'x86_64';
      case Abi.linuxArm64:
        return 'arm64';
      case Abi.linuxArm:
        return 'arm';
      case Abi.linuxIA32:
        return 'i386';
      case Abi.linuxRiscv64:
        return 'riscv64';
      default:
        return null;
    }
  }

  static Map<String, String> get _toolEnv {
    final env = Map<String, String>.from(Platform.environment);
    if (Platform.isLinux && _toolDir != null) {
      // _toolDir 是 bin/，.so 依赖在其兄弟目录 lib/ 下。
      final libDir = p.join(p.dirname(_toolDir!), 'lib');
      final old = env['LD_LIBRARY_PATH'] ?? '';
      env['LD_LIBRARY_PATH'] = old.isEmpty ? libDir : '$libDir:$old';
    }
    if (Platform.isWindows && _toolDir != null) {
      final old = env['PATH'] ?? '';
      env['PATH'] = old.isEmpty ? _toolDir! : '${_toolDir!};$old';
    }
    return env;
  }

  /// 隐藏动画的等待时长：最小化/unmap 动画通常 200~300ms，
  /// flameshot 启动会立刻抓屏，不等动画结束会把窗口缩小的过程截进去
  static const Duration _hideAnimationSettle = Duration(milliseconds: 300);

  static Future<void> _hideWindow() async {
    // macOS 上隐藏主窗口可能导致子进程无法获得屏幕录制权限或窗口焦点，
    // 因此仅对 Windows/Linux 做隐藏处理；macOS 上保持窗口可见。
    if (Platform.isWindows || Platform.isLinux) {
      try {
        // 先置全透明：Windows 11 / 部分 Linux WM 的隐藏/最小化有缩放或
        // 淡出动画，仅 hide() 时动画期间窗口内容仍可见，会被截进图里。
        // 透明后即使合成器还在播动画，窗口内容也不会入镜。
        await windowManager.setOpacity(0);
        await windowManager.hide();
        // 等隐藏动画/合成器完成 unmap，再启动 flameshot 抓屏
        await Future<void>.delayed(_hideAnimationSettle);
      } catch (e) {
        // window_manager 未初始化或平台不支持时忽略；恢复可见性
        try {
          await windowManager.setOpacity(1);
        } catch (_) {}
      }
    }
  }

  static Future<void> _showWindow() async {
    if (Platform.isWindows || Platform.isLinux) {
      try {
        // 先恢复不透明度再显示，避免窗口以透明状态闪一下
        await windowManager.setOpacity(1);
        await windowManager.show();
        await windowManager.focus();
      } catch (e) {
        // ignore
      }
    }
  }

  static String _extractError(ProcessResult result) {
    final stderr = result.stderr.toString().trim();
    final stdout = result.stdout.toString().trim();
    if (stderr.isNotEmpty) return stderr;
    if (stdout.isNotEmpty) return stdout;
    return 'exit code ${result.exitCode}';
  }
}
