import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/my_device_info.dart';
import '../models/online_device.dart';
import '../pc/call_window/main_call_proxy.dart';
import '../platform/platform_chat_permission_provider.dart';
import '../services/cache_service.dart';
import '../services/call_service.dart';
import '../services/chat_service.dart';
import '../services/database.dart';
import '../services/device_info_service.dart';
import '../services/file_storage_service.dart';
import '../services/file_transfer_progress.dart';
import '../services/group_service.dart';
import '../services/settings_service.dart';
import '../services/voice_transcribe_service.dart';

/// 数据库实例
final dbProvider = Provider<AppDatabase>((ref) {
  return AppDatabase();
});

final _dbProvider = Provider<AppDatabase>((ref) {
  return ref.watch(dbProvider);
});

/// ChatService 实例
final chatServiceProvider = Provider<ChatService>((ref) {
  final service = ChatService(
    deviceInfoService: DeviceInfoService(),
    settingsService: SettingsService(),
    fileStorageService: FileStorageService(),
    db: ref.watch(_dbProvider),
  );
  ref.onDispose(() => service.dispose());
  return service;
});

/// ChatService 初始化完成
final chatServiceInitProvider = FutureProvider<void>((ref) async {
  final service = ref.watch(chatServiceProvider);
  await service.init();
});

/// 本机设备信息
final myDeviceInfoProvider = FutureProvider<MyDeviceInfo>((ref) async {
  await ref.watch(chatServiceInitProvider.future);
  return ref.watch(chatServiceProvider).myDeviceInfo;
});

/// 在线设备列表
final onlineDevicesProvider = StreamProvider<List<OnlineDevice>>((ref) {
  final service = ref.watch(chatServiceProvider);
  return service.onlineDevicesStream;
});

/// 所有会话列表，按置顶降序、最后更新时间倒序
final conversationsProvider = StreamProvider<List<Conversation>>((ref) {
  final db = ref.watch(_dbProvider);
  return (db.select(db.conversations)
        ..orderBy([
          (t) => OrderingTerm.desc(t.isPinned),
          (t) => OrderingTerm.desc(t.updatedAt),
        ]))
      .watch();
});

/// 单个会话信息
final conversationProvider = StreamProvider.family<Conversation?, String>(
  (ref, conversationId) {
    final db = ref.watch(_dbProvider);
    return (db.select(db.conversations)
          ..where((c) => c.id.equals(conversationId)))
        .watchSingleOrNull();
  },
);

/// 各会话的发送状态：conversationId -> 'failed' | 'pending'。
///
/// 会话列表行尾据此显示小图标：failed=红色感叹号（发送失败/被拒收）、
/// pending=时钟（对方不在线，消息等待自动重试）。
/// 用 1s 轮询而不是纯 drift 流：pending 消息是"随时间变旧"才需要提示的，
/// 纯流在数据不变时不会重新发射（正常发送的 pending 有 3s 宽限期，避免闪烁）。
final conversationSendStatesProvider = StreamProvider<Map<String, String>>((ref) {
  final db = ref.watch(_dbProvider);
  return (() async* {
    while (true) {
      yield await db.getConversationSendStates();
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  })();
});

/// 会话草稿表（conversationId -> 草稿文本）。聊天面板输入时防抖更新，
/// 会话列表据此显示 [草稿] 前缀；空文本删除草稿。
final conversationDraftsProvider =
    NotifierProvider<ConversationDraftsNotifier, Map<String, String>>(
  ConversationDraftsNotifier.new,
);

class ConversationDraftsNotifier extends Notifier<Map<String, String>> {
  final SettingsService _settings = SettingsService();

  @override
  Map<String, String> build() {
    _load();
    return const {};
  }

  Future<void> _load() async {
    state = await _settings.getAllConversationDrafts();
  }

  /// 更新会话草稿：内存态立即生效（会话列表实时刷新）并落盘；
  /// text 为空时删除草稿。
  Future<void> setDraft(String conversationId, String text) async {
    final current = state[conversationId];
    if (text.isEmpty) {
      if (current == null) return;
      state = {...state}..remove(conversationId);
    } else {
      if (current == text) return;
      state = {...state, conversationId: text};
    }
    await _settings.saveConversationDraft(conversationId, text);
  }
}

/// 某个会话的消息列表（分页）。初始加载最新一页并实时监听新消息；
/// 滚动到顶部时调 [MessageListNotifier.loadMore] 向前翻更早的历史。
final messageListProvider =
    AutoDisposeNotifierProvider.family<MessageListNotifier, MessageListState, String>(
  MessageListNotifier.new,
);

/// 消息分页状态。[messages] 按时间正序；[initialized] 首页加载完成；
/// [hasMore] 顶部还有更早历史；[isLoadingMore] 正在翻页。
class MessageListState {
  final List<Message> messages;
  final bool initialized;
  final bool hasMore;
  final bool isLoadingMore;

  const MessageListState({
    this.messages = const [],
    this.initialized = false,
    this.hasMore = false,
    this.isLoadingMore = false,
  });

  MessageListState copyWith({
    List<Message>? messages,
    bool? initialized,
    bool? hasMore,
    bool? isLoadingMore,
  }) {
    return MessageListState(
      messages: messages ?? this.messages,
      initialized: initialized ?? this.initialized,
      hasMore: hasMore ?? this.hasMore,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
    );
  }
}

class MessageListNotifier extends AutoDisposeFamilyNotifier<MessageListState, String> {
  /// 每页条数
  static const int pageSize = 15;

  late final AppDatabase _db;

  /// 比实时区域更早的历史快照（正序）。历史视为不变，不监听；
  /// 与实时区域按 id 去重后拼接展示。
  List<Message> _older = [];

  /// 实时区域起点 timestamp（含）：初始页最旧一条的时间。
  int _liveFromTs = 0;
  StreamSubscription<List<Message>>? _liveSub;

  @override
  MessageListState build(String arg) {
    _db = ref.watch(_dbProvider);
    ref.onDispose(() => _liveSub?.cancel());
    _init();
    return const MessageListState();
  }

  Future<void> _init() async {
    // 最新一页（倒序返回，翻成正序）
    final page = await _db.getMessagesPage(arg, limit: pageSize);
    final latest = page.reversed.toList();
    // 空会话用 0：表里没有更早的消息，监听结果只会是未来的新消息。
    _liveFromTs = latest.isEmpty ? 0 : latest.first.timestamp;
    state = MessageListState(
      messages: latest,
      initialized: true,
      hasMore: page.length == pageSize,
    );
    // 从初始页起点开始监听：订阅间隙内插入的消息也会被首次快照覆盖，无空洞。
    _liveSub = _db.watchMessagesFrom(arg, _liveFromTs).listen(_onLiveMessages);
  }

  void _onLiveMessages(List<Message> live) {
    // 同毫秒边界的消息可能同时落在 _older 和实时区域，按 id 去重。
    final liveIds = live.map((m) => m.id).toSet();
    final older = _older.where((m) => !liveIds.contains(m.id)).toList();
    state = state.copyWith(messages: [...older, ...live]);
  }

  /// 顶部加载更早一页。调用方负责在完成后保持滚动位置。
  Future<void> loadMore() async {
    if (!state.initialized || state.isLoadingMore || !state.hasMore || state.messages.isEmpty) {
      return;
    }
    state = state.copyWith(isLoadingMore: true);
    final oldest = state.messages.first;
    final page = await _db.getMessagesPage(
      arg,
      limit: pageSize,
      beforeTimestamp: oldest.timestamp,
      beforeId: oldest.id,
    );
    _older = [...page.reversed, ..._older];
    state = state.copyWith(
      messages: [...page.reversed, ...state.messages],
      hasMore: page.length == pageSize,
      isLoadingMore: false,
    );
  }

  /// 跳转到指定消息：清空历史快照，以该消息为实时区域起点重建列表，
  /// 使目标消息出现在列表顶部附近。调用方负责滚动与高亮。
  Future<void> jumpToMessage(String messageId) async {
    final target = await _db.getMessageById(messageId);
    if (target == null || target.conversationId != arg) return;
    // 目标之前是否还有更早历史（决定顶部还能不能向上翻页）。
    final earlier = await _db.getMessagesPage(
      arg,
      limit: 1,
      beforeTimestamp: target.timestamp,
      beforeId: target.id,
    );
    _older = [];
    _liveFromTs = target.timestamp;
    await _liveSub?.cancel();
    state = state.copyWith(
      messages: const [],
      hasMore: earlier.isNotEmpty,
      isLoadingMore: false,
    );
    _liveSub = _db.watchMessagesFrom(arg, _liveFromTs).listen(_onLiveMessages);
  }
}

/// 跳转到会话中某条消息的请求。由搜索结果点击产生，ChatPanel 消费。
class MessageJump {
  final String conversationId;
  final String messageId;

  /// 递增序号：重复跳转同一条消息也能触发监听。
  final int nonce;

  const MessageJump(this.conversationId, this.messageId, this.nonce);
}

/// 待消费的消息跳转请求
final messageJumpProvider = StateProvider<MessageJump?>((ref) => null);

/// 桌面端跳转到指定设置项的请求。由消息气泡等深层组件发起，
/// DesktopHomePage 监听后切换侧边栏到对应设置页。
class SettingsJump {
  /// 设置项 id，见 DesktopHomePage._buildSettingsContent（如 'system'）
  final String item;

  /// 递增序号：重复跳转同一设置项也能触发监听
  final int nonce;

  const SettingsJump(this.item, this.nonce);
}

/// 待消费的设置跳转请求（仅桌面端消费）
final settingsJumpProvider = StateProvider<SettingsJump?>((ref) => null);

/// 语音消息转写状态：转写文本流式追加，内联展示在语音气泡下方。
/// family 参数为消息 id；非 autoDispose，滚动出屏后结果保留。
final audioTranscriptionProvider = NotifierProvider.family<
    AudioTranscriptionNotifier, AudioTranscriptionState, String>(
  AudioTranscriptionNotifier.new,
);

class AudioTranscriptionState {
  /// 是否在气泡下方展示转写区域
  final bool visible;

  /// 已识别的分段文本（流式追加）
  final List<String> segments;

  /// 识别结束（成功或失败均为 true）
  final bool done;

  /// 失败原因；非 null 时 done 也为 true
  final String? error;

  const AudioTranscriptionState({
    this.visible = false,
    this.segments = const [],
    this.done = false,
    this.error,
  });

  AudioTranscriptionState copyWith({
    bool? visible,
    List<String>? segments,
    bool? done,
    String? error,
  }) {
    return AudioTranscriptionState(
      visible: visible ?? this.visible,
      segments: segments ?? this.segments,
      done: done ?? this.done,
      error: error ?? this.error,
    );
  }
}

class AudioTranscriptionNotifier
    extends FamilyNotifier<AudioTranscriptionState, String> {
  StreamSubscription<String>? _sub;

  @override
  AudioTranscriptionState build(String arg) {
    ref.onDispose(() => _sub?.cancel());
    return const AudioTranscriptionState();
  }

  /// 开始转写：重置并订阅识别流；识别中重复调用忽略
  void start({required String serverUrl, required String filePath}) {
    if (state.visible && !state.done) return;
    _sub?.cancel();
    state = const AudioTranscriptionState(visible: true);
    _sub = VoiceTranscribeService.transcribeStream(
      serverUrl: serverUrl,
      filePath: filePath,
    ).listen(
      (segment) =>
          state = state.copyWith(segments: [...state.segments, segment]),
      onError: (Object e) =>
          state = state.copyWith(error: '$e', done: true),
      onDone: () => state = state.copyWith(done: true),
    );
  }

  /// 收起转写区域：中断进行中的识别并清空结果
  void hide() {
    _sub?.cancel();
    state = const AudioTranscriptionState();
  }
}

/// 文件传输进度流
final transferProgressProvider = StreamProvider.family<FileTransferProgress?, String>(
  (ref, messageId) {
    final service = ref.watch(chatServiceProvider);
    return service.transferProgressStream
        .where((p) => p.messageId == messageId)
        .map<FileTransferProgress?>((p) => p);
  },
);

/// 缓存服务
final cacheServiceProvider = Provider<CacheService>((ref) {
  return CacheService();
});

/// 当前主题模式
final themeModeProvider = FutureProvider<ThemeMode>((ref) async {
  final settings = SettingsService();
  return settings.getThemeMode();
});

/// 免打扰会话集合
final mutedConversationsProvider = StreamProvider<Set<String>>((ref) {
  final service = ref.watch(chatServiceProvider);
  return service.mutedConversationsStream;
});

/// 被屏蔽设备集合
final blockedDevicesProvider = StreamProvider<Set<String>>((ref) {
  final service = ref.watch(chatServiceProvider);
  return service.blockedDevicesStream;
});

/// 对方是否正在输入：收到 typing 帧后 6s 内为 true；
/// 收到对方任何消息立即恢复 false（没有 stop 帧，靠超时兜底）。
final typingProvider =
    AutoDisposeNotifierProvider.family<TypingNotifier, bool, String>(
  TypingNotifier.new,
);

class TypingNotifier extends AutoDisposeFamilyNotifier<bool, String> {
  /// 与发送端 6s 节流一致：超过 6s 没有新的 typing 帧就认为对方已停手
  static const Duration _timeout = Duration(seconds: 6);

  Timer? _timer;
  StreamSubscription<TypingEvent>? _sub;

  @override
  bool build(String arg) {
    final service = ref.watch(chatServiceProvider);
    _sub = service.typingStream.listen((event) {
      if (event.deviceId != arg) return;
      if (event.isTyping) {
        _timer?.cancel();
        state = true;
        _timer = Timer(_timeout, () => state = false);
      } else {
        _timer?.cancel();
        state = false;
      }
    });
    ref.onDispose(() {
      _timer?.cancel();
      _sub?.cancel();
    });
    return false;
  }
}

/// 所有已知设备列表（缓存的在线/离线设备）
final knownDevicesProvider = StreamProvider<List<KnownDevice>>((ref) {
  final db = ref.watch(_dbProvider);
  return (db.select(db.knownDevices)
        ..orderBy([(d) => OrderingTerm.desc(d.lastSeenAt)]))
      .watch();
});

/// 头像路径表：deviceId -> 本地缓存文件路径（含本机，key 为自己的 deviceId）。
/// 无头像的设备不在表内，UI 回退首字母头像。
/// 先吐当前快照再跟随流：broadcast 流不重放，晚订阅需要初始状态。
final avatarPathsProvider = StreamProvider<Map<String, String>>((ref) async* {
  final service = ref.watch(chatServiceProvider);
  yield service.avatarPathsSnapshot;
  yield* service.avatarPathsStream;
});

/// 设备昵称解析表：deviceId -> displayName（在线设备优先，已知设备兜底）。
/// 群头像、会话设置面板、群聊发送者昵称等多处共用，
/// 避免每个组件各自遍历全量设备列表重复构建。
final displayNamesProvider = Provider<Map<String, String>>((ref) {
  final known = ref.watch(knownDevicesProvider).valueOrNull ?? [];
  final online = ref.watch(onlineDevicesProvider).valueOrNull ?? [];
  // 在线昵称打底，已知设备的有效名（本地备注优先）覆盖
  return {
    for (final d in online) d.deviceId: d.displayName,
    for (final d in known) d.id: d.effectiveName,
  };
});

/// 会话消息统计：(消息总数, 最早一条消息时间戳)，随消息表实时更新
final conversationStatsProvider = StreamProvider.family<(int, int?), String>(
  (ref, conversationId) {
    final db = ref.watch(_dbProvider);
    return db.watchConversationMessageStats(conversationId);
  },
);

/// 音视频通话服务
final callServiceProvider = Provider<CallService>((ref) {
  final service = CallService(
    chatService: ref.watch(chatServiceProvider),
    permissionProvider: createPlatformChatPermissionProvider(),
  );
  ref.onDispose(() => service.dispose());
  return service;
});

/// CallService 初始化完成（在 ChatService 初始化之后订阅信令流）
final callServiceInitProvider = FutureProvider<void>((ref) async {
  await ref.watch(chatServiceInitProvider.future);
  await ref.watch(callServiceProvider).init();
});

/// 通话状态流（每次先吐出当前状态，再跟随后续变化）
final callStateProvider = StreamProvider<CallState>((ref) async* {
  await ref.watch(callServiceInitProvider.future);
  final service = ref.watch(callServiceProvider);
  yield service.state;
  await for (final state in service.callStateStream) {
    yield state;
  }
});

/// 桌面端通话子窗口代理初始化：订阅信令流，来电时创建通话子窗口
///（移动端不需要，通话在主窗口内进行）
final mainCallProxyInitProvider = FutureProvider<void>((ref) async {
  if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) return;
  await ref.watch(chatServiceInitProvider.future);
  MainCallWindowProxy.instance.install(ref.watch(chatServiceProvider));
});

/// 身份异常告警流：已信任设备的握手公钥与信任 pin 不一致时发出
final identityAlertProvider = StreamProvider<IdentityAlert>((ref) {
  final service = ref.watch(chatServiceProvider);
  return service.identityAlertStream;
});

/// 文件接收确认请求流：关闭"自动接收文件"后，收到 1:1 文件消息时发出，
/// UI（main.dart）监听弹"接收/拒绝"对话框
final fileReceiveRequestProvider = StreamProvider<FileReceiveRequest>((ref) {
  final service = ref.watch(chatServiceProvider);
  return service.fileRequestStream;
});

/// 群聊服务（群主中心制）
final groupServiceProvider = Provider<GroupService>((ref) {
  final service = GroupService(
    chatService: ref.watch(chatServiceProvider),
    db: ref.watch(_dbProvider),
  );
  ref.onDispose(() => service.dispose());
  return service;
});

/// GroupService 初始化完成（在 ChatService 初始化之后订阅群聊事件流）
final groupServiceInitProvider = FutureProvider<void>((ref) async {
  await ref.watch(chatServiceInitProvider.future);
  await ref.watch(groupServiceProvider).init();
});

/// 群会话 id：`group:<groupId>`（复用 GroupService 的统一约定）
String groupConversationId(String groupId) =>
    GroupService.conversationIdOf(groupId);

/// 群列表，按创建时间倒序（数据源为 DB，GroupService 负责落库）
final groupsProvider = StreamProvider<List<Group>>((ref) {
  final db = ref.watch(_dbProvider);
  return db.watchGroups();
});

/// 单个群信息
final groupProvider = StreamProvider.family<Group?, String>((ref, groupId) {
  final db = ref.watch(_dbProvider);
  return (db.select(db.groups)..where((g) => g.groupId.equals(groupId)))
      .watchSingleOrNull();
});

/// 群成员列表，按入群时间正序
final groupMembersProvider =
    StreamProvider.family<List<GroupMember>, String>((ref, groupId) {
  final db = ref.watch(_dbProvider);
  return db.watchGroupMembers(groupId);
});

/// 本机是否是群主
final isGroupOwnerProvider = Provider.family<bool, String>((ref, groupId) {
  final group = ref.watch(groupProvider(groupId)).valueOrNull;
  final myDeviceInfo = ref.watch(myDeviceInfoProvider).valueOrNull;
  if (group == null || myDeviceInfo == null) return false;
  return group.ownerDeviceId == myDeviceInfo.deviceId;
});

/// 群消息列表（分页），family 参数为 groupId。
/// 结构仿 [messageListProvider]，但分页键是 groupSeq 而不是 timestamp：
/// 群消息一律按 groupSeq 排序（各端时钟有漂移，timestamp 只用于显示）。
final groupMessageListProvider = AutoDisposeNotifierProvider.family<
    GroupMessageListNotifier, MessageListState, String>(
  GroupMessageListNotifier.new,
);

class GroupMessageListNotifier
    extends AutoDisposeFamilyNotifier<MessageListState, String> {
  /// 每页条数
  static const int pageSize = 15;

  late final AppDatabase _db;

  /// 比实时区域更早的历史快照（groupSeq 正序）。历史视为不变，不监听；
  /// 与实时区域按 id 去重后拼接展示。
  List<Message> _older = [];

  /// 实时区域起点 groupSeq（含）：初始页最旧一条的序号，空群为 0。
  int _liveFromSeq = 0;
  StreamSubscription<List<Message>>? _liveSub;

  @override
  MessageListState build(String arg) {
    _db = ref.watch(_dbProvider);
    ref.onDispose(() => _liveSub?.cancel());
    _init();
    return const MessageListState();
  }

  Future<void> _init() async {
    // 最新一页（dao 按 groupSeq 倒序返回，翻成正序）
    final page = await _db.getGroupMessagesPageBySeq(arg, limit: pageSize);
    final latest = page.reversed.toList();
    _liveFromSeq = latest.isEmpty ? 0 : (latest.first.groupSeq ?? 0);
    state = MessageListState(
      messages: latest,
      initialized: true,
      hasMore: page.length == pageSize,
    );
    // 从初始页起点开始监听：订阅间隙内插入的消息也会被首次快照覆盖，无空洞。
    _liveSub =
        _db.watchGroupMessagesFrom(arg, _liveFromSeq).listen(_onLiveMessages);
  }

  void _onLiveMessages(List<Message> live) {
    // 边界消息可能同时落在 _older 和实时区域，按 id 去重。
    final liveIds = live.map((m) => m.id).toSet();
    final older = _older.where((m) => !liveIds.contains(m.id)).toList();
    state = state.copyWith(messages: [...older, ...live]);
  }

  /// 顶部加载更早一页。调用方负责在完成后保持滚动位置。
  Future<void> loadMore() async {
    if (!state.initialized ||
        state.isLoadingMore ||
        !state.hasMore ||
        state.messages.isEmpty) {
      return;
    }
    state = state.copyWith(isLoadingMore: true);
    final oldestSeq = state.messages.first.groupSeq;
    final page = await _db.getGroupMessagesPageBySeq(
      arg,
      limit: pageSize,
      beforeSeq: oldestSeq,
    );
    _older = [...page.reversed, ..._older];
    state = state.copyWith(
      messages: [...page.reversed, ...state.messages],
      hasMore: page.length == pageSize,
      isLoadingMore: false,
    );
  }

  /// 跳转到指定消息：清空历史快照，以该消息为实时区域起点重建列表，
  /// 使目标消息出现在列表顶部附近。调用方负责滚动与高亮。
  /// 与 1:1 的 [MessageListNotifier.jumpToMessage] 同构，分页键为 groupSeq。
  Future<void> jumpToMessage(String messageId) async {
    final target = await _db.getMessageById(messageId);
    if (target == null ||
        target.conversationId != 'group:$arg' ||
        target.groupSeq == null) {
      return;
    }
    // 目标之前是否还有更早历史（决定顶部还能不能向上翻页）。
    final earlier = await _db.getGroupMessagesPageBySeq(
      arg,
      limit: 1,
      beforeSeq: target.groupSeq,
    );
    _older = [];
    _liveFromSeq = target.groupSeq!;
    await _liveSub?.cancel();
    state = state.copyWith(
      messages: const [],
      hasMore: earlier.isNotEmpty,
      isLoadingMore: false,
    );
    _liveSub =
        _db.watchGroupMessagesFrom(arg, _liveFromSeq).listen(_onLiveMessages);
  }
}


/// 全局字体缩放：档位见 [SettingsService.fontScaleFactors]，
/// main.dart 用 MediaQuery textScaler 全局生效。启动时读持久化档位。
final fontScaleProvider = NotifierProvider<FontScaleNotifier, double>(
  FontScaleNotifier.new,
);

class FontScaleNotifier extends Notifier<double> {
  int _index = SettingsService.defaultFontSizeIndex;

  @override
  double build() {
    _load();
    return SettingsService.fontScaleFactors[_index];
  }

  Future<void> _load() async {
    _index = await SettingsService().getFontSizeIndex();
    state = SettingsService.fontScaleFactors[_index];
  }

  /// 先通知再落盘：滑块拖动不能等磁盘 IO 返回才回弹
  Future<void> setIndex(int index) async {
    if (index < 0 || index >= SettingsService.fontScaleFactors.length) return;
    _index = index;
    state = SettingsService.fontScaleFactors[index];
    await SettingsService().setFontSizeIndex(index);
  }
}

/// 界面语言模式：'follow_system' | 'zh' | 'en'。
/// 应用文案是硬编码中文，切换英文只影响 Material 组件内建文案（已知边界）。
final localeProvider = NotifierProvider<LocaleModeNotifier, String>(
  LocaleModeNotifier.new,
);

class LocaleModeNotifier extends Notifier<String> {
  @override
  String build() {
    _load();
    return 'follow_system';
  }

  Future<void> _load() async {
    state = await SettingsService().getLocaleMode();
  }

  Future<void> setMode(String mode) async {
    state = mode;
    await SettingsService().setLocaleMode(mode);
  }
}

/// 设备分组列表（文件夹式，纯本地不同步），按 sortOrder/createdAt 升序
final deviceGroupsProvider = StreamProvider<List<DeviceGroup>>((ref) {
  final db = ref.watch(_dbProvider);
  return db.watchDeviceGroups();
});

/// 未分组分区的排序值（默认 -1 最上），与命名分组的 sortOrder 同场排序。
/// 未分组是虚拟分组没有 DB 行，顺序持久化在 SettingsService。
final ungroupedSortOrderProvider =
    NotifierProvider<UngroupedSortOrderNotifier, int>(
  UngroupedSortOrderNotifier.new,
);

class UngroupedSortOrderNotifier extends Notifier<int> {
  @override
  int build() {
    _load();
    return -1;
  }

  Future<void> _load() async {
    state = await SettingsService().getUngroupedSortOrder();
  }

  Future<void> setOrder(int value) async {
    state = value;
    await SettingsService().setUngroupedSortOrder(value);
  }
}
