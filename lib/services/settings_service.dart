import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/turn_server.dart';

/// 应用设置服务
///
/// 管理可用户配置的端口、主题等设置项。
class SettingsService {
  static const _udpPortKey = 'wflanchat_udp_port';
  static const _tcpPortKey = 'wflanchat_tcp_port';
  static const _themeModeKey = 'wflanchat_theme_mode';
  static const _fontSizeIndexKey = 'wflanchat_font_size_index';
  static const _localeModeKey = 'wflanchat_locale_mode';
  static const _mutedConversationsKey = 'wflanchat_muted_conversations';
  static const _blockedDevicesKey = 'wflanchat_blocked_devices';
  static const _groupOfflineNoticeAckKey = 'wflanchat_group_offline_notice_ack';
  static const _eulaAcceptedKey = 'wflanchat_eula_accepted';
  static const _windowBoundsKey = 'wflanchat_window_bounds';
  static const _closeToTrayKey = 'wflanchat_close_to_tray';
  static const _ungroupedSortOrderKey = 'wflanchat_ungrouped_sort_order';
  static const _fileSaveRootKey = 'wflanchat_file_save_root';
  static const _autoAcceptFilesKey = 'wflanchat_auto_accept_files';
  static const _voiceServerUrlKey = 'wflanchat_voice_server_url';
  static const _turnServersKey = 'wflanchat_turn_servers';
  static const _conversationDraftsKey = 'wflanchat_conversation_drafts';

  static const int defaultUdpPort = 9877;
  static const int defaultTcpPort = 0; // 0 表示随机端口
  static const ThemeMode defaultThemeMode = ThemeMode.system;

  /// 获取 UDP 发现端口
  Future<int> getUdpPort() async {
    final prefs = await SharedPreferences.getInstance();
    return _clampPort(prefs.getInt(_udpPortKey) ?? defaultUdpPort);
  }

  /// 设置 UDP 发现端口
  Future<void> setUdpPort(int port) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_udpPortKey, _clampPort(port));
  }

  /// 获取 TCP 服务端口，0 表示随机分配
  Future<int> getTcpPort() async {
    final prefs = await SharedPreferences.getInstance();
    return _clampPort(prefs.getInt(_tcpPortKey) ?? defaultTcpPort, allowZero: true);
  }

  /// 设置 TCP 服务端口，0 表示随机分配
  Future<void> setTcpPort(int port) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_tcpPortKey, _clampPort(port, allowZero: true));
  }

  /// 获取主题模式
  Future<ThemeMode> getThemeMode() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_themeModeKey);
    return _themeModeFromString(value);
  }

  /// 设置主题模式
  Future<void> setThemeMode(ThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeModeKey, mode.name);
  }

  /// 字体大小档位。持久化的是 index 而不是倍数，
  /// 以后调整倍数不会让老用户的选择漂移到别的档位。
  static const List<double> fontScaleFactors = [0.90, 1.0, 1.15, 1.30, 1.45];
  static const int defaultFontSizeIndex = 1;

  /// 获取字体大小档位 index
  Future<int> getFontSizeIndex() async {
    final prefs = await SharedPreferences.getInstance();
    final index = prefs.getInt(_fontSizeIndexKey) ?? defaultFontSizeIndex;
    return index.clamp(0, fontScaleFactors.length - 1);
  }

  /// 设置字体大小档位 index
  Future<void> setFontSizeIndex(int index) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_fontSizeIndexKey, index);
  }

  /// 获取界面语言模式：'follow_system' 或 kAppLanguages 中的语言 tag（'zh'、'zh-Hant'、'en' 等）
  Future<String> getLocaleMode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_localeModeKey) ?? 'follow_system';
  }

  /// 设置界面语言模式（'follow_system' 或语言 tag，见 kAppLanguages）。
  Future<void> setLocaleMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_localeModeKey, mode);
  }

  /// 获取免打扰会话集合
  Future<Set<String>> getMutedConversations() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_mutedConversationsKey) ?? [];
    return list.toSet();
  }

  /// 设置单个会话免打扰状态
  Future<void> setConversationMuted(String conversationId, bool muted) async {
    final prefs = await SharedPreferences.getInstance();
    final mutedSet = await getMutedConversations();
    if (muted) {
      mutedSet.add(conversationId);
    } else {
      mutedSet.remove(conversationId);
    }
    await prefs.setStringList(_mutedConversationsKey, mutedSet.toList());
  }

  /// 查询会话是否免打扰
  Future<bool> isConversationMuted(String conversationId) async {
    final mutedSet = await getMutedConversations();
    return mutedSet.contains(conversationId);
  }

  /// 获取被屏蔽设备集合
  Future<Set<String>> getBlockedDevices() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_blockedDevicesKey) ?? [];
    return list.toSet();
  }

  /// 设置单个设备屏蔽状态
  Future<void> setDeviceBlocked(String deviceId, bool blocked) async {
    final prefs = await SharedPreferences.getInstance();
    final blockedSet = await getBlockedDevices();
    if (blocked) {
      blockedSet.add(deviceId);
    } else {
      blockedSet.remove(deviceId);
    }
    await prefs.setStringList(_blockedDevicesKey, blockedSet.toList());
  }

  /// 查询设备是否被屏蔽
  Future<bool> isDeviceBlocked(String deviceId) async {
    final blockedSet = await getBlockedDevices();
    return blockedSet.contains(deviceId);
  }

  /// 群聊"有成员离线可能收不到消息"提示是否已确认（确认后不再提示）
  Future<bool> getGroupOfflineNoticeAck() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_groupOfflineNoticeAckKey) ?? false;
  }

  /// 记录群聊离线提示已确认
  Future<void> setGroupOfflineNoticeAck() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_groupOfflineNoticeAckKey, true);
  }

  /// 用户协议（EULA）是否已同意（App Store 1.2 合规：首次使用前必须展示）
  Future<bool> getEulaAccepted() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_eulaAcceptedKey) ?? false;
  }

  /// 记录用户已同意用户协议
  Future<void> setEulaAccepted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_eulaAcceptedKey, true);
  }

  /// 关闭窗口时是否最小化到托盘（false = 直接退出应用），默认 true
  Future<bool> getCloseToTray() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_closeToTrayKey) ?? true;
  }

  /// 设置关闭窗口行为（托盘常驻 / 直接退出）
  Future<void> setCloseToTray(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_closeToTrayKey, value);
  }

  /// 读取持久化的窗口位置与尺寸（x, y, w, h），首次启动返回 null
  Future<(double, double, double, double)?> getWindowBounds() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_windowBoundsKey);
    if (list == null || list.length != 4) return null;
    final values = list.map(double.tryParse).toList();
    if (values.any((v) => v == null)) return null;
    final (x, y, w, h) = (values[0]!, values[1]!, values[2]!, values[3]!);
    // 尺寸小于最小窗口（900x640）视为脏数据丢弃
    if (w < 900 || h < 640) return null;
    return (x, y, w, h);
  }

  /// 持久化窗口位置与尺寸（拖动/缩放时防抖调用）
  Future<void> saveWindowBounds(double x, double y, double w, double h) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_windowBoundsKey, [
      x.toString(),
      y.toString(),
      w.toString(),
      h.toString(),
    ]);
  }

  /// 自定义文件保存根目录（仅桌面端提供设置入口）；
  /// null/空 = 默认（应用文档目录/files）。存量文件不迁移。
  Future<String?> getFileSaveRoot() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_fileSaveRootKey);
    return value == null || value.isEmpty ? null : value;
  }

  /// 设置文件保存根目录，传 null/空 恢复默认
  Future<void> setFileSaveRoot(String? path) async {
    final prefs = await SharedPreferences.getInstance();
    if (path == null || path.isEmpty) {
      await prefs.remove(_fileSaveRootKey);
    } else {
      await prefs.setString(_fileSaveRootKey, path);
    }
  }

  /// 是否自动接收 1:1 文件消息（false = 接收前弹确认），默认 true
  Future<bool> getAutoAcceptFiles() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_autoAcceptFilesKey) ?? true;
  }

  /// 设置文件自动接收开关
  Future<void> setAutoAcceptFiles(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoAcceptFilesKey, value);
  }

  /// 语音转文字服务地址（wf-voice 的 HTTP 地址，如 http://192.168.1.10:12435）；
  /// null/空 = 未配置，语音消息"转文字"功能不可用。
  /// TURN / STUN 服务器列表（音视频通话 ICE 用，可配置多个）。
  /// 存储为 JSON 数组字符串；解析失败时视为未配置。
  Future<List<TurnServer>> getTurnServers() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_turnServersKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(TurnServer.fromJson)
          .where((server) => server.url.trim().isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  /// 保存 TURN / STUN 服务器列表（传空列表即清空配置）
  Future<void> setTurnServers(List<TurnServer> servers) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _turnServersKey,
      jsonEncode(servers.map((server) => server.toJson()).toList()),
    );
  }

  Future<String?> getVoiceServerUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_voiceServerUrlKey);
    return value == null || value.isEmpty ? null : value;
  }

  /// 设置语音转文字服务地址，传 null/空 清除
  Future<void> setVoiceServerUrl(String? url) async {
    final prefs = await SharedPreferences.getInstance();
    if (url == null || url.isEmpty) {
      await prefs.remove(_voiceServerUrlKey);
    } else {
      await prefs.setString(_voiceServerUrlKey, url);
    }
  }

  /// 未分组分区的排序值（默认 -1 = 排在所有命名分组之前）。
  /// 未分组是虚拟分组没有 DB 行，顺序与命名分组的 sortOrder 同场比较。
  Future<int> getUngroupedSortOrder() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_ungroupedSortOrderKey) ?? -1;
  }

  /// 设置未分组分区的排序值
  Future<void> setUngroupedSortOrder(int value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_ungroupedSortOrderKey, value);
  }

  /// 读取会话草稿（退出时未发送的输入内容），无草稿返回 null
  Future<String?> getConversationDraft(String conversationId) async {
    final prefs = await SharedPreferences.getInstance();
    return _readConversationDrafts(prefs)[conversationId];
  }

  /// 所有会话草稿（conversationId -> 草稿文本），会话列表展示 [草稿] 前缀用
  Future<Map<String, String>> getAllConversationDrafts() async {
    final prefs = await SharedPreferences.getInstance();
    return _readConversationDrafts(prefs);
  }

  /// 保存会话草稿；text 为空时删除该会话的草稿。
  /// 草稿随输入防抖落盘，退后台/进程被杀时已保存的内容不丢。
  Future<void> saveConversationDraft(String conversationId, String text) async {
    final prefs = await SharedPreferences.getInstance();
    final drafts = _readConversationDrafts(prefs);
    if (text.isEmpty) {
      drafts.remove(conversationId);
    } else {
      drafts[conversationId] = text;
    }
    await prefs.setString(_conversationDraftsKey, jsonEncode(drafts));
  }

  Map<String, String> _readConversationDrafts(SharedPreferences prefs) {
    final raw = prefs.getString(_conversationDraftsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      return (jsonDecode(raw) as Map)
          .map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return {};
    }
  }

  static ThemeMode _themeModeFromString(String? value) {
    return ThemeMode.values.firstWhere(
      (m) => m.name == value,
      orElse: () => defaultThemeMode,
    );
  }

  /// 校验端口范围
  /// allowZero: true 时 0 表示随机端口
  static int _clampPort(int port, {bool allowZero = false}) {
    if (allowZero && port == 0) return 0;
    if (port < 1024 || port > 65535) {
      return allowZero ? defaultTcpPort : defaultUdpPort;
    }
    return port;
  }
}
