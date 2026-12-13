import 'dart:io';

import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../l10n/service_strings.dart';
import '../utils/logger.dart';

/// 任务栏/Dock 上的未读与提醒。
///
/// - Windows：任务栏按钮闪动 + 未读数 overlay 图标（原生实现见
///   windows/runner/flutter_window.cpp）
/// - macOS：Dock 图标数字角标 + 一次性的 Dock 弹跳
/// - Linux：窗口标题带未读数 + 任务栏 urgency hint
///
/// 免打扰的会话不会调用 [requestAttention]；未读数本身仍然展示，
/// 因为"消息仍然未读"这一事实不应被免打扰吞掉。
class TaskbarService {
  TaskbarService._();

  static final TaskbarService instance = TaskbarService._();

  static const _channel = MethodChannel('wflanchat/app');

  final _log = Logger('TaskbarService');

  bool _initialized = false;
  int _unreadCount = 0;
  int? _attentionRequestId;

  static bool get isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  void init() {
    if (_initialized || !isDesktop) return;
    _initialized = true;
  }

  /// 更新未读总数：Windows 任务栏 overlay、macOS Dock 角标、Linux 标题
  Future<void> updateUnreadCount(int count) async {
    if (!isDesktop) return;
    if (count < 0) count = 0;
    final changed = count != _unreadCount;
    _unreadCount = count;
    if (!changed) return;

    try {
      if (Platform.isMacOS) {
        await windowManager.setBadgeLabel(count > 0 ? '$count' : '');
      } else if (Platform.isWindows) {
        await _channel.invokeMethod<void>('setTaskbarUnreadCount', {
          'count': count,
          'description': count > 0
              ? trService('trayUnreadMessages', {'count': '$count'})
              : '',
        });
      } else if (Platform.isLinux) {
        await windowManager.setTitle(
          count > 0
              ? '${trService('appTitle')} ($count)'
              : trService('appTitle'),
        );
      }
    } catch (e) {
      _log.w('updateUnreadCount($count) failed: $e');
    }
  }

  /// 收到新消息（非免打扰）时提醒用户：Windows 闪任务栏、macOS Dock 弹跳、
  /// Linux 任务栏 urgency。重复调用是幂等的。
  Future<void> requestAttention() async {
    if (!isDesktop) return;
    try {
      if (Platform.isMacOS) {
        final previous = _attentionRequestId;
        if (previous != null && previous != 0) {
          await _channel.invokeMethod<void>('cancelUserAttention', {
            'id': previous,
          });
        }
        _attentionRequestId = await _channel.invokeMethod<int>(
          'requestUserAttention',
        );
      } else if (Platform.isWindows) {
        await _channel.invokeMethod<void>('flashTaskbar');
      } else if (Platform.isLinux) {
        await _channel.invokeMethod<void>('setTaskbarUrgency', {
          'urgent': true,
        });
      }
    } catch (e) {
      _log.w('requestAttention failed: $e');
    }
  }

  /// 窗口回到前台/用户读掉会话后停止提醒，但保留未读角标
  Future<void> clearAttention() async {
    if (!isDesktop) return;
    try {
      if (Platform.isMacOS) {
        final id = _attentionRequestId;
        _attentionRequestId = null;
        if (id != null) {
          await _channel.invokeMethod<void>('cancelUserAttention', {'id': id});
        }
      } else if (Platform.isWindows) {
        await _channel.invokeMethod<void>('stopTaskbarFlash');
      } else if (Platform.isLinux) {
        await _channel.invokeMethod<void>('setTaskbarUrgency', {
          'urgent': false,
        });
      }
    } catch (e) {
      _log.w('clearAttention failed: $e');
    }
  }

  /// 语言切换后刷新 Linux 标题（含未读数）
  Future<void> refreshLocale() async {
    if (!isDesktop || !Platform.isLinux) return;
    try {
      await windowManager.setTitle(
        _unreadCount > 0
            ? '${trService('appTitle')} ($_unreadCount)'
            : trService('appTitle'),
      );
    } catch (e) {
      _log.w('refreshLocale failed: $e');
    }
  }
}
