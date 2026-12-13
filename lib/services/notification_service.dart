import 'dart:async';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../l10n/service_strings.dart';
import '../utils/logger.dart';
import 'taskbar_service.dart';

/// 本地通知服务
///
/// 用于在应用收到新消息时弹出系统通知。支持 Android / iOS / Windows /
/// macOS / Linux / HarmonyOS NEXT（鸿蒙构建需换成 SIG 的
/// flutter_local_notifications 全平台 fork，API 需与当前版本对齐）。
class NotificationService {
  static final _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final _log = Logger('NotificationService');
  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  StreamController<String>? _tapController;

  /// 会话 id -> 系统通知 id。Windows/部分 Linux 通知服务对负数 id 支持
  /// 不一致，统一收敛到 31 位正整数；用 FNV-1a 而不是 String.hashCode，
  /// 保证应用重启后同一个会话仍是同一个通知 id（便于撤掉旧通知）。
  static int notificationIdFor(String conversationId) {
    var hash = 0x811C9DC5;
    for (final unit in conversationId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash;
  }

  /// 通知点击事件流，payload 为 conversationId
  Stream<String> get notificationTapStream {
    _tapController ??= StreamController<String>.broadcast();
    return _tapController!.stream;
  }

  /// 初始化通知插件
  Future<void> init() async {
    if (_initialized) return;

    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );
    const darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    final linuxSettings = LinuxInitializationSettings(
      defaultActionName: trService('trayShow'),
    );
    const windowsSettings = WindowsInitializationSettings(
      // Windows 通知头部展示的应用名。AUMID 固定，避免随语言切换产生多个
      // 开始菜单快捷方式。
      appName: '野火邻信',
      appUserModelId: 'cn.wildfirechat.lanchat',
      guid: '8d3e2d67-4f9c-4a5a-a1a7-3f0f2f9b7c61',
    );

    final initSettings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
      macOS: darwinSettings,
      linux: linuxSettings,
      windows: windowsSettings,
    );

    try {
      final ok = await _notifications.initialize(
        settings: initSettings,
        onDidReceiveNotificationResponse: (response) {
          final payload = response.payload;
          _log.i('onDidReceiveNotificationResponse: payload=$payload');
          if (payload != null && payload.isNotEmpty) {
            _tapController?.add(payload);
          }
        },
      );
      _initialized = true;
      _log.i('init: notification plugin initialized (ok=$ok)');
    } catch (e) {
      _log.e('init: failed to initialize notification plugin', e);
    }
  }

  /// 显示新消息通知。返回是否真正交给了系统通知中心。
  ///
  /// [badgeCount] 为当前未读总数，用于 Android 通知的数字角标
  ///（Windows/Linux/macOS 的任务栏未读由 [TaskbarService] 单独维护）。
  Future<bool> showMessageNotification({
    required int id,
    required String title,
    required String body,
    String? payload,
    int? badgeCount,
  }) async {
    if (!_initialized) {
      _log.w('showMessageNotification: not initialized');
      return false;
    }

    final androidDetails = AndroidNotificationDetails(
      'wflanchat_messages',
      trService('notifChannelMessages'),
      channelDescription: trService('notifChannelDesc'),
      // 聊天消息用 high：Android 8+ 会以横幅/提示条形式出现，同时仍受
      // 通知渠道与系统免打扰控制。
      importance: Importance.high,
      priority: Priority.high,
      channelShowBadge: true,
      number: badgeCount,
    );
    // Apple 平台不用通知自带的 badgeNumber：iOS 没有"已读后清角标"的
    // 直接 API，容易留下过期数字。macOS 的 Dock 角标由 TaskbarService
    // 统一维护，能随未读数实时归零。
    const darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );
    final linuxDetails = LinuxNotificationDetails(
      icon: ThemeLinuxIcon('dialog-information'),
      urgency: LinuxNotificationUrgency.normal,
      defaultActionName: trService('trayShow'),
    );
    const windowsDetails = WindowsNotificationDetails();

    final notificationDetails = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
      macOS: darwinDetails,
      linux: linuxDetails,
      windows: windowsDetails,
    );

    try {
      await _notifications.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: notificationDetails,
        payload: payload,
      );
      // 系统通知 + 任务栏提醒一起出现，三个位置（托盘/任务栏/通知中心）
      // 对同一条消息给出反馈。
      await TaskbarService.instance.requestAttention();
      _log.i('showMessageNotification: id=$id, title=$title');
      return true;
    } catch (e) {
      _log.e('showMessageNotification: failed', e);
      return false;
    }
  }

  /// 会话被读到后移除它的系统通知（Windows 未打包应用上 cancel 可能无效，
  /// 由插件/系统限制决定，不影响应用内未读状态）。
  Future<void> cancelForConversation(String conversationId) async {
    if (!_initialized) return;
    try {
      await _notifications.cancel(id: notificationIdFor(conversationId));
    } catch (e) {
      _log.w('cancelForConversation($conversationId) failed: $e');
    }
  }

  /// 请求通知权限（iOS / macOS / Android 13+）
  Future<bool> requestPermission() async {
    if (Platform.isIOS) {
      final result = await _notifications
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: true, sound: true);
      _log.i('requestPermission: iOS result=$result');
      return result ?? false;
    }
    if (Platform.isMacOS) {
      final result = await _notifications
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: true, sound: true);
      _log.i('requestPermission: macOS result=$result');
      return result ?? false;
    }
    if (Platform.isAndroid) {
      final androidPlugin = _notifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      final result = await androidPlugin?.requestNotificationsPermission();
      _log.i('requestPermission: Android result=$result');
      return result ?? false;
    }
    return true;
  }
}
