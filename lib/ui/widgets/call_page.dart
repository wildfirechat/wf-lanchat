import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../providers/chat_providers.dart';
import '../../services/call_service.dart';
import '../../l10n/app_strings.dart';
import 'device_avatar.dart';

/// 一对一音视频通话页（全平台共用的全屏页面）
///
/// 由 main.dart 监听通话状态流统一 push；状态回到 idle（挂断/结束）时自动 pop。
class CallPage extends ConsumerStatefulWidget {
  const CallPage({super.key});

  @override
  ConsumerState<CallPage> createState() => _CallPageState();
}

class _CallPageState extends ConsumerState<CallPage> {
  /// 每秒刷新通话时长显示
  Timer? _ticker;

  /// 本地小窗（画中画）位置
  Offset _pipOffset = const Offset(20, 60);

  bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 通话结束（状态回 idle）时自动退出本页
    ref.listen(callStateProvider, (previous, next) {
      final status = next.valueOrNull?.status;
      if (status == null || status == CallStatus.idle) {
        if (Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      }
    });

    final state = ref.watch(callStateProvider).valueOrNull;
    if (state == null) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: SizedBox.expand(),
      );
    }

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Stack(
            children: [
              _buildBackground(state),
              _buildTopInfo(state),
              _buildControls(state),
            ],
          ),
        ),
      ),
    );
  }

  /// 背景层：视频画面或深色底
  Widget _buildBackground(CallState state) {
    if (state.audioOnly) {
      return const SizedBox.expand();
    }
    final service = ref.read(callServiceProvider);
    final hasRemote = service.remoteRenderer.srcObject != null;
    final showRemote = state.status == CallStatus.connected && hasRemote;

    return Stack(
      children: [
        // 接通后显示远端画面，否则显示本地预览
        Positioned.fill(
          child: showRemote
              ? RTCVideoView(
                  service.remoteRenderer,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                )
              : RTCVideoView(
                  service.localRenderer,
                  mirror: true,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                ),
        ),
        // 接通后的本地画中画小窗，可拖动
        if (showRemote)
          Positioned(
            left: _pipOffset.dx,
            top: _pipOffset.dy,
            child: GestureDetector(
              onPanUpdate: (details) {
                setState(() => _pipOffset += details.delta);
              },
              child: SizedBox(
                width: 100,
                height: 150,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    color: Colors.black54,
                    child: RTCVideoView(
                      service.localRenderer,
                      mirror: true,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 顶部信息：头像、昵称、状态/时长
  Widget _buildTopInfo(CallState state) {
    // 视频接通后顶部信息压到最简（昵称+时长），避免遮挡画面
    final compact = !state.audioOnly && state.status == CallStatus.connected;

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Column(
        children: [
          SizedBox(height: compact ? 24 : 80),
          if (!compact) ...[
            DeviceAvatar(
              name: state.peerName,
              deviceId: state.peerDeviceId,
              radius: 44,
              fontSize: 32,
            ),
            const SizedBox(height: 16),
          ],
          Text(
            state.peerName,
            style: const TextStyle(fontSize: 22, color: Colors.white),
          ),
          const SizedBox(height: 8),
          Text(
            _statusText(context, state),
            style: TextStyle(fontSize: 15, color: Colors.grey[400]),
          ),
        ],
      ),
    );
  }

  String _statusText(BuildContext context, CallState state) {
    switch (state.status) {
      case CallStatus.outgoing:
        return context.tr('callWaiting');
      case CallStatus.incoming:
        return state.audioOnly
            ? context.tr('callInviteAudio')
            : context.tr('callInviteVideo');
      case CallStatus.connecting:
        return context.tr('callConnecting');
      case CallStatus.connected:
        final connectedAt = state.connectedAt;
        if (connectedAt == null) return '';
        final seconds =
            (DateTime.now().millisecondsSinceEpoch - connectedAt) ~/ 1000;
        final m = (seconds ~/ 60).toString().padLeft(2, '0');
        final s = (seconds % 60).toString().padLeft(2, '0');
        return '$m:$s';
      case CallStatus.idle:
        return '';
    }
  }

  /// 底部控制栏
  Widget _buildControls(CallState state) {
    final service = ref.read(callServiceProvider);
    final buttons = <Widget>[];

    if (state.status == CallStatus.incoming) {
      buttons.addAll([
        _ControlButton(
          icon: Icons.call_end,
          color: Colors.red,
          label: context.tr('callDecline'),
          onTap: service.reject,
        ),
        _ControlButton(
          icon: state.audioOnly ? Icons.call : Icons.videocam,
          color: Colors.green,
          label: context.tr('callAccept'),
          onTap: service.accept,
        ),
      ]);
    } else {
      if (state.status == CallStatus.connected) {
        buttons.add(
          _ControlButton(
            icon: state.isMicMuted ? Icons.mic_off : Icons.mic,
            label: state.isMicMuted
                ? context.tr('callMuted')
                : context.tr('callMic'),
            onTap: service.toggleMic,
          ),
        );
        if (_isMobile) {
          buttons.add(
            _ControlButton(
              icon: state.isSpeakerOn ? Icons.volume_up : Icons.volume_off,
              label: context.tr('callSpeaker'),
              active: state.isSpeakerOn,
              onTap: service.toggleSpeaker,
            ),
          );
        }
        if (!state.audioOnly) {
          buttons.add(
            _ControlButton(
              icon: state.isCameraOff ? Icons.videocam_off : Icons.videocam,
              label: context.tr('callCamera'),
              onTap: service.toggleCamera,
            ),
          );
          if (_isMobile) {
            buttons.add(
              _ControlButton(
                icon: Icons.cameraswitch,
                label: context.tr('callFlip'),
                onTap: service.switchCamera,
              ),
            );
          }
        }
      }
      buttons.add(
        _ControlButton(
          icon: Icons.call_end,
          color: Colors.red,
          label: context.tr('callHangup'),
          onTap: service.hangup,
        ),
      );
    }

    return Positioned(
      bottom: 40,
      left: 0,
      right: 0,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: buttons,
      ),
    );
  }
}

/// 通话控制栏圆形按钮
class _ControlButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;
  final bool active;
  final VoidCallback onTap;

  const _ControlButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final bgColor = color ?? (active ? Colors.white : Colors.white24);
    final iconColor = color != null
        ? Colors.white
        : (active ? Colors.black87 : Colors.white);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: bgColor,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 60,
              height: 60,
              child: Icon(icon, color: iconColor, size: 28),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          style: TextStyle(fontSize: 12, color: Colors.grey[400]),
        ),
      ],
    );
  }
}
