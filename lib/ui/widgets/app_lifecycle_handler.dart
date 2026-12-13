import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/chat_providers.dart';
import '../../services/app_visibility_service.dart';

/// 应用生命周期处理器
///
/// 监听应用生命周期与桌面端退出信号，在应用关闭/销毁前主动调用
/// [ChatService.dispose]，触发 UDP 下线广播，让局域网内其他设备尽快感知。
class AppLifecycleHandler extends ConsumerStatefulWidget {
  final Widget child;

  const AppLifecycleHandler({super.key, required this.child});

  @override
  ConsumerState<AppLifecycleHandler> createState() =>
      _AppLifecycleHandlerState();
}

class _AppLifecycleHandlerState extends ConsumerState<AppLifecycleHandler>
    with WidgetsBindingObserver {
  final List<StreamSubscription<ProcessSignal>> _signalSubs = [];
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenExitSignals();
  }

  @override
  void dispose() {
    _cancelSignalSubs();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    developer.log('AppLifecycleHandler: lifecycle state=$state');
    AppVisibilityService.instance.onLifecycleState(state);
    if (state == AppLifecycleState.detached) {
      _disposeService('lifecycle-detached');
    } else if (state == AppLifecycleState.inactive) {
      // 系统权限弹窗（iOS 本地网络/通知）出现时 app 进入 inactive。
      // 不停止网络，只标记：若发生在首次启动窗口内，回前台时重建
      // socket（权限授予前创建的 socket 无法收发局域网流量）。
      ref.read(chatServiceProvider).onAppInactive();
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      // 移动端后台：广播下线并停掉所有网络活动。
      // hidden 比 paused 先到（iOS），尽早开始争取在挂起前把下线包发出去；
      // onAppPaused 幂等，paused 再到时是空转
      ref.read(chatServiceProvider).onAppPaused();
    } else if (state == AppLifecycleState.resumed) {
      // 回前台：重新监听端口、恢复发现并广播上线
      ref.read(chatServiceProvider).onAppResumed();
    }
  }

  void _listenExitSignals() {
    if (Platform.isAndroid ||
        Platform.isIOS ||
        Platform.operatingSystem == 'ohos') {
      return;
    }

    try {
      _signalSubs.add(ProcessSignal.sigint.watch().listen(_onExitSignal));
      if (!Platform.isWindows) {
        _signalSubs.add(ProcessSignal.sigterm.watch().listen(_onExitSignal));
      }
      developer.log('AppLifecycleHandler: listening exit signals');
    } catch (e, stack) {
      developer.log(
        'AppLifecycleHandler: failed to listen exit signals',
        error: e,
        stackTrace: stack,
      );
    }
  }

  void _cancelSignalSubs() {
    for (final sub in _signalSubs) {
      sub.cancel();
    }
    _signalSubs.clear();
  }

  void _onExitSignal(ProcessSignal signal) {
    developer.log('AppLifecycleHandler: received exit signal $signal');
    _disposeService('exit-signal-$signal');
  }

  Future<void> _disposeService(String reason) async {
    if (_disposed) return;
    _disposed = true;

    try {
      final service = ref.read(chatServiceProvider);
      developer.log('AppLifecycleHandler: disposing ChatService (reason=$reason)');
      await service.dispose();
      developer.log('AppLifecycleHandler: ChatService disposed');
    } catch (e, stack) {
      developer.log(
        'AppLifecycleHandler: failed to dispose ChatService',
        error: e,
        stackTrace: stack,
      );
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
