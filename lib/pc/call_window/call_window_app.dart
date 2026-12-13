import 'dart:async';
import 'dart:io';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../l10n/app_strings.dart';
import '../../l10n/service_strings.dart';
import '../../platform/platform_chat_permission_provider.dart';
import '../../providers/chat_providers.dart';
import '../../services/call_service.dart';
import '../../services/settings_service.dart';
import '../../ui/widgets/call_page.dart';
import '../multi_window/window_event_channel.dart';

/// 通话子窗口 App（desktop_multi_window 子引擎入口，见 main.dart 分发）。
///
/// WebRTC 引擎在本 isolate 运行（PeerConnection/采集/渲染无法跨引擎）；
/// 信令与通话记录经 [WindowEventChannel] 由主窗口代理（MainCallWindowProxy）。
/// UI 直接复用 [CallPage]，靠 ProviderScope 覆盖把服务换成本地实例。
class CallWindowApp extends StatefulWidget {
  final int windowId;
  final Map<String, dynamic> arguments;

  const CallWindowApp({
    super.key,
    required this.windowId,
    required this.arguments,
  });

  @override
  State<CallWindowApp> createState() => _CallWindowAppState();
}

class _CallWindowAppState extends State<CallWindowApp> with WindowListener {
  late final CallService _service;
  final _signalEvents = StreamController<Map<String, dynamic>>.broadcast();

  /// 界面语言模式（与主窗口同一设置源；子窗口是独立 isolate，需自行加载）
  String _localeMode = 'follow_system';

  bool _closeSent = false;

  @override
  void initState() {
    super.initState();
    final args = widget.arguments;
    final peerId = args['peerDeviceId'] as String? ?? '';
    final peerName = args['peerName'] as String? ?? trService('user');

    _service = CallService(
      permissionProvider: createPlatformChatPermissionProvider(),
      signaling: _IpcSignaling(_signalEvents),
      callLogSink: _IpcCallLogSink(),
      peerInfo: _StaticPeerInfo(peerId, peerName),
      myDeviceId: args['myDeviceId'] as String?,
    );

    // 主窗口转发的信令 → 喂给本地 CallService
    WindowEventChannel().register('call.signal', (event) async {
      if (event is Map) {
        _signalEvents.add(event.cast<String, dynamic>());
      }
      return null;
    });
    WindowEventChannel().listen();

    // 通话结束（状态回 idle）：延迟关窗，给bye/收尾留时间
    _service.callStateStream.listen((state) {
      if (state.status == CallStatus.idle) {
        Future.delayed(const Duration(milliseconds: 400), _closeWindow);
      }
    });

    unawaited(_init(args));
  }

  Future<void> _init(Map<String, dynamic> args) async {
    // 子窗口是独立 isolate：从设置读语言，MaterialApp locale 与 trService
    // 都靠它跟随应用内语言设置（默认跟随系统）
    final localeMode = await SettingsService().getLocaleMode();
    serviceLocaleTag = localeMode == 'follow_system' ? null : localeMode;
    if (mounted) setState(() => _localeMode = localeMode);

    await _service.init();
    // 通知主窗口 ready：主代理补发窗口创建前排队的信令（来电 invite）
    await WindowEventChannel
        .invoke(0, 'call.ready', {'windowId': widget.windowId});
    // 主叫模式：ready 后自动拨出
    if (args['mode'] == 'outgoing') {
      unawaited(_service.startCall(
        args['peerDeviceId'] as String? ?? '',
        audioOnly: args['audioOnly'] as bool? ?? true,
      ));
    }
    // 首帧后初始化 window_manager：标题 + 拦截关闭按钮（关闭=挂断）
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await windowManager.ensureInitialized();
      await windowManager.setTitle(trService('callWindowTitle'));
      await windowManager.setPreventClose(true);
      windowManager.addListener(this);
    });
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _signalEvents.close();
    super.dispose();
  }

  /// 窗口关闭按钮 = 挂断（setPreventClose(true)，这里手动收尾）。
  /// 关窗走 desktop_multi_window 自己的通道，不用 windowManager.close()
  ///（macOS 未初始化完时其 _mainWindow 为 nil 强解包直接崩进程）。
  @override
  Future<void> onWindowClose() async {
    await _service.hangup();
    await _closeWindow();
  }

  Future<void> _closeWindow() async {
    if (_closeSent) return;
    _closeSent = true;
    await WindowEventChannel.invoke(
        0, 'call.windowClosed', {'windowId': widget.windowId});
    // Windows 的 WindowController.close() 也只是发送 SC_CLOSE，
    // window_manager 在 preventClose=true 时会把它拦截，导致窗口关不掉。
    // 先解除拦截再关窗；macOS 保持原路径，避免未初始化时访问原生窗口。
    if (Platform.isWindows) {
      await windowManager.setPreventClose(false);
    }
    await WindowController.fromWindowId(widget.windowId).close();
  }

  @override
  Widget build(BuildContext context) {
    final args = widget.arguments;
    final peerId = args['peerDeviceId'] as String? ?? '';
    final avatarPath = args['peerAvatarPath'] as String? ?? '';
    return ProviderScope(
      overrides: [
        callServiceProvider.overrideWithValue(_service),
        callServiceInitProvider.overrideWith((ref) async {}),
        // 子窗口没有 DB/头像服务：头像路径由创建参数带过来
        avatarPathsProvider.overrideWith(
          (ref) => Stream.value({
            if (peerId.isNotEmpty && avatarPath.isNotEmpty)
              peerId: avatarPath,
          }),
        ),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        // 独立 MaterialApp 也要声明本地化配置，否则 CallPage 里的
        // context.tr 解析不到应用语言（回退中文）
        locale: _localeMode == 'follow_system'
            ? null
            : localeForLanguageTag(_localeMode),
        supportedLocales: kSupportedLocales,
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const CallPage(),
      ),
    );
  }
}

/// [CallSignalingTransport] 的 IPC 实现：send 转发主窗口，events 来自主窗口转发
class _IpcSignaling implements CallSignalingTransport {
  final StreamController<Map<String, dynamic>> _events;
  _IpcSignaling(this._events);

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  @override
  Future<void> send(String peerDeviceId, Map<String, dynamic> metadata) {
    return WindowEventChannel.invoke(0, 'call.signal', {
      'peerDeviceId': peerDeviceId,
      'metadata': metadata,
    });
  }
}

/// [CallLogSink] 的 IPC 实现：主窗口代写通话记录（DB 只在主窗口）
class _IpcCallLogSink implements CallLogSink {
  @override
  void writeCallLog(
    String peerDeviceId, {
    required bool audioOnly,
    required int durationSec,
    required String result,
  }) {
    unawaited(WindowEventChannel.invoke(0, 'call.log', {
      'peerDeviceId': peerDeviceId,
      'audioOnly': audioOnly,
      'durationSec': durationSec,
      'result': result,
    }));
  }
}

/// [CallPeerInfoProvider] 的静态实现：创建参数已带对端昵称；
/// 在线检查主窗口建窗前已做过，这里恒 true
class _StaticPeerInfo implements CallPeerInfoProvider {
  final String _peerId;
  final String _peerName;
  _StaticPeerInfo(this._peerId, this._peerName);

  @override
  String peerName(String deviceId) =>
      deviceId == _peerId ? _peerName : trService('user');

  @override
  bool isOnline(String deviceId) => true;
}
