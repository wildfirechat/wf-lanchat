import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:window_manager/window_manager.dart';

import 'l10n/app_strings.dart';
import 'l10n/service_strings.dart';
import 'pc/call_window/call_window_app.dart';
import 'pc/media_preview_window/media_preview_window_app.dart';
import 'pc/multi_window/sub_window_binding.dart';
import 'pc/multi_window/window_kind.dart';
import 'providers/chat_providers.dart';
import 'services/call_service.dart';
import 'services/chat_service.dart';
import 'services/settings_service.dart';
import 'services/single_instance_service.dart';
import 'services/taskbar_service.dart';
import 'services/tray_service.dart';
import 'theme/app_colors.dart';
import 'theme/cjk_font.dart';
import 'theme/app_theme.dart';
import 'ui/app_navigator.dart';
import 'ui/desktop/desktop_home_page.dart';
import 'ui/mobile/mobile_home_page.dart';
import 'ui/widgets/app_lifecycle_handler.dart';
import 'ui/widgets/call_page.dart';
import 'ui/widgets/file_receive_dialog.dart';
import 'utils/logger.dart';

final _log = Logger('Main');

/// 窗口位置/尺寸持久化：移动、缩放、关闭时防抖保存，
/// 下次启动恢复原窗口位置与大小（见 main() 桌面初始化段）。
class _WindowBoundsPersistence extends WindowListener {
  Timer? _saveTimer;

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () async {
      final b = await windowManager.getBounds();
      await SettingsService()
          .saveWindowBounds(b.left, b.top, b.width, b.height);
    });
  }

  @override
  void onWindowMoved() => _scheduleSave();

  @override
  void onWindowResized() => _scheduleSave();

  @override
  void onWindowClose() => _scheduleSave();
}

/// 通话页是否已在栈上，防止状态流重复 push
bool _callPageShowing = false;

/// 身份异常告警弹窗队列（同一时刻只弹一个）
final List<IdentityAlert> _pendingIdentityAlerts = [];
bool _identityAlertShowing = false;

/// 文件接收确认弹窗队列（关闭"自动接收文件"后，同一时刻只弹一个）
final List<FileReceiveRequest> _pendingFileRequests = [];
bool _fileRequestShowing = false;

Future<void> main([List<String>? args]) async {
  // desktop_multi_window 子窗口入口：独立 Flutter Engine 重入 main，
  // args = ['multi_window', windowId, 创建参数 JSON]
  final effectiveArgs = args ?? const <String>[];
  if (effectiveArgs.isNotEmpty && effectiveArgs[0] == 'multi_window') {
    // 必须用子窗口专用 binding：macOS 多引擎会收到错误的 hidden/paused
    // 生命周期，framework 关闭帧调度（计时不走、黑屏）
    SubWindowWidgetsBinding.ensureInitialized();
    final windowId = int.parse(effectiveArgs[1]);
    final arguments = effectiveArgs.length > 2
        ? jsonDecode(effectiveArgs[2]) as Map<String, dynamic>
        : <String, dynamic>{};
    switch (arguments[kWindowKindKey]) {
      case kMediaPreviewWindowKind:
        runApp(MediaPreviewWindowApp(windowId: windowId, arguments: arguments));
      case kCallWindowKind:
      default:
        runApp(CallWindowApp(windowId: windowId, arguments: arguments));
    }
    return;
  }

  WidgetsFlutterBinding.ensureInitialized();

  // Linux 上中文可能显示成方块：先把随包中文字体注册进引擎（找不到就退回系统字体，
  // 见 linux/packaging/fonts 与 theme/cjk_font.dart）。
  await loadBundledCjkFont();

  // 单实例检查必须最先做：已有实例时通知它显示窗口，本进程直接退出，
  // 不能走后面的窗口/托盘初始化（否则会多出一个消息窗口和托盘图标）
  final canRun = await SingleInstanceService.ensureSingleInstance();                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               
  if (!canRun) {
    // 不能用 dart:io 的 exit()：Windows 上引擎线程存在时 CRT 清理会死锁，
    // 进程退不掉。走原生通道 terminateApp 强杀（Windows/Linux/macOS 均已
    // 实现）；通道缺失时退回 exit(0)。
    try {
      await const MethodChannel('wflanchat/app').invokeMethod('terminateApp');
    } catch (_) {
      exit(0);
    }
    return;
  }

  // 服务层语言尽早就位：托盘菜单等在 runApp 之前就调用 trService，
  // 等 MyApp build 再设置会已被系统语言写入
  final initialLocaleMode = await SettingsService().getLocaleMode();
  serviceLocaleTag =
      initialLocaleMode == 'follow_system' ? null : initialLocaleMode;

  if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
    // 桌面端：限制窗口最小尺寸。
    // 首次启动以最小尺寸（900x640）居中显示；后续启动恢复上次关闭前的
    // 窗口位置与尺寸（移动/缩放时防抖持久化）。
    // macOS 的系统标题栏在 MainFlutterWindow.swift 中隐藏，由 Flutter 侧自绘布局。
    await windowManager.ensureInitialized();
    // Windows：尽早隐藏系统标题栏（在原生首帧 Show 之前），
    // 改用 Flutter 自绘标题栏（WindowsCaption）；macOS 用原生自绘交通灯，
    // Linux 保持系统标题栏。
    if (Platform.isWindows) {
      await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
    }
    // 系统托盘：尽早初始化，使关窗最小化到托盘的拦截在窗口显示前生效，
    // 避免首帧出来前用户点关闭直接触发引擎退出。
    await TrayService.instance.init();
    TaskbarService.instance.init();
    final savedBounds = await SettingsService().getWindowBounds();
    final windowOptions = WindowOptions(
      size: savedBounds != null
          ? Size(savedBounds.$3, savedBounds.$4)
          : const Size(900, 640),
      center: savedBounds == null,
      minimumSize: const Size(900, 640),
    );
    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      if (savedBounds != null) {
        await windowManager.setPosition(Offset(savedBounds.$1, savedBounds.$2));
      }
      await windowManager.show();
      await windowManager.focus();
    });
    windowManager.addListener(_WindowBoundsPersistence());
    _log.i('desktop window initialized (min 900x640, '
        '${savedBounds != null ? 'restored bounds' : 'first launch centered'})');
    _log.i('desktop window initialized (min 900x640, centered)');
    // 开机自启动插件初始化（设置页开关生效后由系统持久化）
    launchAtStartup.setup(
      appName: '野火邻信',
      appPath: Platform.resolvedExecutable,
    );
  }

  runApp(const ProviderScope(child: MyApp()));
}

class MyApp extends ConsumerWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeModeAsync = ref.watch(themeModeProvider);
    final fontScale = ref.watch(fontScaleProvider);
    final localeMode = ref.watch(localeProvider);

    // 服务层（无 BuildContext）的语言跟随应用内设置；null = 跟随系统
    serviceLocaleTag = localeMode == 'follow_system' ? null : localeMode;

    // 语言设置变化：刷新托盘菜单/tooltip（原生组件，不随 rebuild 更新）
    ref.listen(localeProvider, (prev, next) {
      if (prev == next) return;
      serviceLocaleTag = next == 'follow_system' ? null : next;
      if (TrayService.isDesktop) {
        TrayService.instance.refreshLocale();
        TaskbarService.instance.refreshLocale();
      }
    });

    // 桌面端：初始化通话子窗口代理（订阅信令流，来电时创建通话子窗口）
    ref.watch(mainCallProxyInitProvider);

    // 通话状态变化：进入呼叫/来电状态时自动打开全屏通话页（通话页自行在结束时 pop）。
    // 仅移动端：桌面端通话在独立子窗口（MainCallWindowProxy），主窗口的
    // CallService 不初始化，否则来电会主窗口/子窗口双起
    if (Platform.isAndroid ||
        Platform.isIOS ||
        Platform.operatingSystem == 'ohos') {
      ref.listen(callStateProvider, (previous, next) {
        final status = next.valueOrNull?.status;
        final inCall = status == CallStatus.outgoing ||
            status == CallStatus.incoming ||
            status == CallStatus.connecting ||
            status == CallStatus.connected;
        if (inCall && !_callPageShowing) {
          _callPageShowing = true;
          navigatorKey.currentState
              ?.push(MaterialPageRoute(builder: (_) => const CallPage()))
              .then((_) => _callPageShowing = false);
        }
      });
    }

    // 身份异常告警：已信任设备的公钥与信任 pin 不一致时弹窗，请用户人工核对
    ref.listen(identityAlertProvider, (previous, next) {
      final alert = next.valueOrNull;
      if (alert == null) return;
      _pendingIdentityAlerts.add(alert);
      _showNextIdentityAlert(ref);
    });

    // 文件接收确认：关闭"自动接收文件"后，收到 1:1 文件消息时弹"接收/拒绝"
    ref.listen(fileReceiveRequestProvider, (previous, next) {
      final request = next.valueOrNull;
      if (request == null) return;
      _pendingFileRequests.add(request);
      _showNextFileRequest(ref);
    });

    // 桌面端：未读总数同步到系统托盘（macOS title + tooltip）
    if (TrayService.isDesktop) {
      ref.listen(conversationsProvider, (previous, next) {
        final total = next.valueOrNull?.fold<int>(
              0,
              (sum, c) => sum + c.unreadCount,
            ) ??
            0;
        TrayService.instance.updateUnreadCount(total);
        TaskbarService.instance.updateUnreadCount(total);
      });
    }

    return AppLifecycleHandler(
      child: MaterialApp(
        // MaterialApp 的 title 拿不到 context，用 onGenerateTitle 走 tr()
        onGenerateTitle: (context) => context.tr('appTitle'),
        debugShowCheckedModeBanner: false,
        navigatorKey: navigatorKey,
        // 颜色全部来自 AppColors 令牌，移动端与 PC 端同色系（见 app_theme.dart）。
        theme: buildAppTheme(AppColors.light, Brightness.light),
        darkTheme: buildAppTheme(AppColors.dark, Brightness.dark),
        themeMode: themeModeAsync.value ?? ThemeMode.system,
        // 界面语言：null = 跟随系统（按系统 locale 匹配 kSupportedLocales，未支持回退中文）。
        // 支持 11 种语言，见 lib/l10n/app_strings.dart 的 kAppLanguages。
        locale: localeMode == 'follow_system'
            ? null
            : localeForLanguageTag(localeMode),
        supportedLocales: kSupportedLocales,
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        // 全局字体缩放：档位来自 fontScaleProvider，设置后即时生效
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(fontScale)),
          child: child!,
        ),
        // 鸿蒙用 operatingSystem 判断（Platform.isOhos 仅存在于鸿蒙 fork SDK，
        // 桌面/移动标准 SDK 调用会直接崩溃）
        home: (Platform.isAndroid ||
                Platform.isIOS ||
                Platform.operatingSystem == 'ohos')
            ? const MobileHomePage()
            : const DesktopHomePage(),
      ),
    );
  }
}

/// 依次弹出身份异常告警（同一时刻只弹一个，其余的排队）
void _showNextIdentityAlert(WidgetRef ref) {
  if (_identityAlertShowing || _pendingIdentityAlerts.isEmpty) return;
  final context = navigatorKey.currentContext;
  if (context == null) return;

  final alert = _pendingIdentityAlerts.removeAt(0);
  _identityAlertShowing = true;

  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Colors.orange),
          const SizedBox(width: 8),
          Text(dialogContext.tr('identityAlertTitle')),
        ],
      ),
      content: Text(
        dialogContext.trp('identityAlertBody', {
          'fingerprint': alert.deviceId.substring(0, 8),
          'name': alert.displayName ?? dialogContext.tr('unknown'),
        }),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(dialogContext);
            ref.read(chatServiceProvider).rejectNewIdentity(alert.deviceId);
            _identityAlertShowing = false;
            _showNextIdentityAlert(ref);
          },
          child: Text(dialogContext.tr('identityAlertDistrust')),
        ),
        FilledButton(
          onPressed: () {
            Navigator.pop(dialogContext);
            ref
                .read(chatServiceProvider)
                .acceptNewIdentity(alert.deviceId, alert.publicKey);
            _identityAlertShowing = false;
            _showNextIdentityAlert(ref);
          },
          child: Text(dialogContext.tr('identityAlertTrust')),
        ),
      ],
    ),
  );
}

/// 依次弹出文件接收确认（同一时刻只弹一个，其余的排队）
Future<void> _showNextFileRequest(WidgetRef ref) async {
  if (_fileRequestShowing || _pendingFileRequests.isEmpty) return;
  final context = navigatorKey.currentContext;
  if (context == null) return;

  final request = _pendingFileRequests.removeAt(0);
  _fileRequestShowing = true;
  try {
    await showFileReceiveDialog(
      context,
      ref.read(chatServiceProvider),
      request,
    );
  } finally {
    _fileRequestShowing = false;
    // 队列里可能还有等待的请求
    if (_pendingFileRequests.isNotEmpty) {
      unawaited(_showNextFileRequest(ref));
    }
  }
}
