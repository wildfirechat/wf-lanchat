import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../utils/mention_utils.dart';

part 'database.g.dart';

/// 会话表，以对方 deviceId 为主键
class Conversations extends Table {
  TextColumn get id => text()(); // 对方 deviceId
  TextColumn get displayName => text().nullable()();
  TextColumn get lastMessageId => text().nullable()();
  TextColumn get lastMessagePreview => text().nullable()();
  IntColumn get unreadCount => integer().withDefault(const Constant(0))();
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 已知设备表：缓存所有见过或当前在线的设备
class KnownDevices extends Table {
  TextColumn get id => text()(); // 对方 deviceId（公钥指纹）
  TextColumn get displayName => text()();
  IntColumn get lastSeenAt => integer()();
  TextColumn get platform => text().nullable()(); // 对方平台与系统版本
  TextColumn get deviceName => text().nullable()(); // 对方设备名（系统名，不可改）
  TextColumn get publicKey => text().nullable()(); // 对方长期公钥 base64（信任 pin）
  TextColumn get trustState => text().nullable()(); // trusted / blocked
  IntColumn get firstTrustedAt => integer().nullable()(); // 首次信任时间戳
  IntColumn get verifiedAt => integer().nullable()(); // 人工指纹核对时间戳
  TextColumn get groupId => text().nullable()(); // 设备分组（null=未分组，纯本地不同步）
  TextColumn get remark => text().nullable()(); // 备注名（纯本地不同步，展示优先于对方昵称）

  @override
  Set<Column> get primaryKey => {id};
}

/// 设备分组表（文件夹式：每个设备最多属于一个分组，纯本地不同步）
class DeviceGroups extends Table {
  TextColumn get groupId => text()(); // uuid
  TextColumn get name => text()();
  IntColumn get sortOrder => integer()(); // 分区排序（上移/下移交换）
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => {groupId};
}

/// 消息表
@TableIndex(
  name: 'idx_messages_conversation_ts',
  columns: {#conversationId, #timestamp},
)
@TableIndex(
  name: 'idx_messages_conversation_seq',
  columns: {#conversationId, #groupSeq},
)
@TableIndex(name: 'idx_messages_status', columns: {#status})
class Messages extends Table {
  TextColumn get id => text()(); // 全局唯一消息ID
  TextColumn get conversationId => text()(); // 对方 deviceId
  TextColumn get senderDeviceId => text()();
  BoolColumn get isMe => boolean().withDefault(const Constant(false))();
  TextColumn get type => text()(); // text | image | audio | file
  TextColumn get content => text().nullable()();
  TextColumn get fileName => text().nullable()();
  IntColumn get fileSize => integer().nullable()();
  IntColumn get audioDurationSeconds => integer().nullable()(); // 语音时长（秒）
  TextColumn get filePath => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  TextColumn get replyToMessageId => text().nullable()(); // 回复的目标消息ID
  TextColumn get mentions => text().nullable()(); // 被@成员 deviceId 的 JSON 数组；含 'all' 表示@所有人（仅群消息）
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  IntColumn get timestamp => integer()();
  IntColumn get groupSeq => integer().nullable()(); // 群消息全局序号（群主分配），1:1 消息为 null

  @override
  Set<Column> get primaryKey => {id};
}

/// 群表（群主中心制）
class Groups extends Table {
  TextColumn get groupId => text()();
  TextColumn get name => text()();
  TextColumn get ownerDeviceId => text()();
  IntColumn get epoch => integer().withDefault(const Constant(0))(); // 成员关系版本号，每次变更+1
  IntColumn get lastSeq => integer().withDefault(const Constant(0))(); // 已分配的最大 groupSeq，分配时递增落库
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => {groupId};
}

/// 群成员表：只存 deviceId，昵称/头像显示时实时 join 本地设备缓存
class GroupMembers extends Table {
  TextColumn get groupId => text()();
  TextColumn get deviceId => text()();
  TextColumn get role => text()(); // owner / member / kicked（kicked 为本机"已被移出"标记）
  IntColumn get joinedAt => integer()();

  @override
  Set<Column> get primaryKey => {groupId, deviceId};
}

/// 群主侧扇出台账：成员 delivered 后删行
@TableIndex(
  name: 'idx_group_fanout_status',
  columns: {#status, #updatedAt},
)
@TableIndex(
  name: 'idx_group_fanout_member',
  columns: {#groupId, #memberDeviceId},
)
class GroupFanout extends Table {
  TextColumn get groupId => text()();
  IntColumn get groupSeq => integer()();
  TextColumn get memberDeviceId => text()();
  TextColumn get status => text().withDefault(const Constant('pending'))(); // pending / sent / delivered
  // 最近一次状态写入时间（毫秒）：'sent' 超时降级的判定依据
  IntColumn get updatedAt => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {groupId, groupSeq, memberDeviceId};
}

@DriftDatabase(tables: [Conversations, Messages, KnownDevices, DeviceGroups, Groups, GroupMembers, GroupFanout])
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());

  /// 测试专用：注入内存数据库执行器（如 [NativeDatabase.memory()]），
  /// 避免单元测试依赖 path_provider 与真实数据库文件。
  @visibleForTesting
  AppDatabase.forTesting(super.executor);

  @override
  int get schemaVersion => 13;

  // 应用未发布，不维护升级路径：只保留最新结构的建表。
  // 开发期改了 schema 就删掉 wflanchat_database.sqlite 重建
  //（macOS 在 ~/Library/Application Support/cn.wildfirechat.lanchat）。
  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (m) async {
        await m.createAll();
      },
    );
  }

  /// 插入或更新会话
  Future<void> upsertConversation(ConversationsCompanion companion) async {
    await into(conversations).insertOnConflictUpdate(companion);
  }

  /// 获取所有会话，按置顶降序、最后更新时间倒序
  Future<List<Conversation>> getAllConversations() async {
    return (select(conversations)
      ..orderBy([
        (t) => OrderingTerm.desc(t.isPinned),
        (t) => OrderingTerm.desc(t.updatedAt),
      ]))
        .get();
  }

  /// 所有会话未读数之和（通知角标/托盘/任务栏用）
  Future<int> getTotalUnreadCount() async {
    final sum = conversations.unreadCount.sum();
    final query = selectOnly(conversations)..addColumns([sum]);
    final row = await query.getSingle();
    return row.read(sum) ?? 0;
  }

  /// 置顶/取消置顶会话
  Future<void> pinConversation(String conversationId, bool isPinned) async {
    await (update(conversations)..where((c) => c.id.equals(conversationId)))
        .write(ConversationsCompanion(isPinned: Value(isPinned)));
  }

  /// 插入消息
  Future<void> insertMessage(MessagesCompanion companion) async {
    await into(messages).insertOnConflictUpdate(companion);
  }

  /// 获取需要自动重试的消息（pending 或 failed，重试次数 < maxRetryCount）
  Future<List<Message>> getMessagesNeedingRetry(int maxRetryCount) async {
    return (select(messages)
          ..where((m) =>
              (m.status.equals('pending') | m.status.equals('failed')) &
              m.isMe.equals(true) &
              m.retryCount.isSmallerThanValue(maxRetryCount))
          ..orderBy([(m) => OrderingTerm.asc(m.timestamp)]))
        .get();
  }

  /// 本机发出的群上行消息中，超过 [olderThanMs] 仍是 pending 的
  ///（没等到群主编号扇回，说明群主实际没收到），用于超时置 failed。
  Future<List<Message>> getStalePendingGroupUplinks(int olderThanMs) {
    final cutoff = DateTime.now().millisecondsSinceEpoch - olderThanMs;
    return (select(messages)
          ..where((m) =>
              m.isMe.equals(true) &
              m.status.equals('pending') &
              m.conversationId.like('group:%') &
              m.timestamp.isSmallerThanValue(cutoff)))
        .get();
  }

  /// 把会话中"已发送但未收到送达回执"的本机消息降级回 pending，
  /// 等待重连后补发（连接断开/判定对方实际下线时调用）。
  /// 重发按 messageId 去重（接收端 insertOnConflictUpdate），不会重复落库。
  Future<void> downgradeUndeliveredToPending(String conversationId) async {
    await (update(messages)
          ..where((m) =>
              m.conversationId.equals(conversationId) &
              m.isMe.equals(true) &
              m.status.equals('sent')))
        .write(const MessagesCompanion(status: Value('pending')));
  }

  /// 找出有"超过 [olderThanMs] 仍未收到送达回执"消息的会话 ID 集合，
  /// 用于回执超时判定对方实际已下线。
  Future<Set<String>> getConversationsWithStaleSentMessages(
      int olderThanMs) async {
    final cutoff = DateTime.now().millisecondsSinceEpoch - olderThanMs;
    final query = selectOnly(messages)
      ..addColumns([messages.conversationId])
      ..where(messages.isMe.equals(true) &
          messages.status.equals('sent') &
          messages.timestamp.isSmallerThanValue(cutoff));
    final rows = await query.get();
    return rows
        .map((r) => r.read(messages.conversationId))
        .whereType<String>()
        .toSet();
  }

  /// 待发送消息的宽限期：刚发出的 pending 消息通常毫秒级就会变成 sent，
  /// 只有超过该时长仍未发出的（典型：对方不在线、等对方上线后自动重试）
  /// 才在会话列表提示"等待发送"，避免正常发送时图标闪一下。
  static const Duration pendingSendGrace = Duration(seconds: 3);

  /// 各会话的"发送状态"：conversationId -> 'failed' | 'pending'。
  ///
  /// - 'failed'：存在发送失败（failed）或被对方拒收（rejected）的己方消息，红色感叹号；
  /// - 'pending'：存在超过 [pendingSendGrace] 仍未发出的己方消息（对方不在线，
  ///   后台每 10s 自动重试），显示"等待发送"时钟图标；
  /// failed 优先级高于 pending；已送达/已撤回的会话不在结果里。
  Future<Map<String, String>> getConversationSendStates() async {
    final pendingThreshold =
        DateTime.now().millisecondsSinceEpoch - pendingSendGrace.inMilliseconds;
    final rows = await customSelect(
      "SELECT conversation_id, "
      "MAX(CASE WHEN status IN ('failed', 'rejected') THEN 1 ELSE 0 END) AS has_failed, "
      "MIN(CASE WHEN status = 'pending' THEN timestamp END) AS first_pending_at "
      "FROM messages WHERE is_me = 1 AND status IN ('pending', 'failed', 'rejected') "
      "GROUP BY conversation_id",
      readsFrom: {messages},
    ).get();

    final result = <String, String>{};
    for (final row in rows) {
      final id = row.read<String>('conversation_id');
      final hasFailed = row.read<int>('has_failed') > 0;
      final firstPendingAt = row.readNullable<int>('first_pending_at');
      if (hasFailed) {
        result[id] = 'failed';
      } else if (firstPendingAt != null && firstPendingAt < pendingThreshold) {
        result[id] = 'pending';
      }
    }
    return result;
  }

  /// 增加消息重试次数
  Future<void> incrementMessageRetryCount(String messageId) async {
    final current = await (select(messages)
          ..where((m) => m.id.equals(messageId)))
        .getSingleOrNull();
    final count = (current?.retryCount ?? 0) + 1;
    await (update(messages)..where((m) => m.id.equals(messageId)))
        .write(MessagesCompanion(retryCount: Value(count)));
  }

  /// 设置消息重试次数
  Future<void> updateMessageRetryCount(String messageId, int count) async {
    await (update(messages)..where((m) => m.id.equals(messageId)))
        .write(MessagesCompanion(retryCount: Value(count)));
  }

  /// 获取某个会话的所有消息，按时间正序
  Future<List<Message>> getMessagesForConversation(String conversationId) async {
    return (select(messages)
      ..where((m) => m.conversationId.equals(conversationId))
      ..orderBy([(m) => OrderingTerm.asc(m.timestamp)]))
        .get();
  }

  /// 分页取会话消息，按（时间, id）倒序返回（最新在前）。
  /// 传入 beforeTimestamp/beforeId 时取比这条消息更早的一页，用于向上翻历史。
  Future<List<Message>> getMessagesPage(
    String conversationId, {
    required int limit,
    int? beforeTimestamp,
    String? beforeId,
  }) {
    final query = select(messages)
      ..where((m) => m.conversationId.equals(conversationId));
    if (beforeTimestamp != null && beforeId != null) {
      // 同毫秒的消息用 id 字典序做次序 tie-break，保证翻页不重不漏。
      query.where((m) =>
          m.timestamp.isSmallerThanValue(beforeTimestamp) |
          (m.timestamp.equals(beforeTimestamp) & m.id.isSmallerThanValue(beforeId)));
    }
    query
      ..orderBy([
        (m) => OrderingTerm.desc(m.timestamp),
        (m) => OrderingTerm.desc(m.id),
      ])
      ..limit(limit);
    return query.get();
  }

  /// 监听会话中 timestamp >= fromTimestamp 的消息（实时区域），按（时间, id）正序。
  Stream<List<Message>> watchMessagesFrom(String conversationId, int fromTimestamp) {
    return (select(messages)
          ..where((m) =>
              m.conversationId.equals(conversationId) &
              m.timestamp.isBiggerOrEqualValue(fromTimestamp))
          ..orderBy([
            (m) => OrderingTerm.asc(m.timestamp),
            (m) => OrderingTerm.asc(m.id),
          ]))
        .watch();
  }

  /// 监听会话统计：(消息总数, 最早一条消息时间戳)，无消息时时间为 null。
  /// 聚合查询的 watch：消息表变化时自动重算，比监听全量消息便宜。
  Stream<(int, int?)> watchConversationMessageStats(String conversationId) {
    final countExp = messages.id.count();
    final firstTsExp = messages.timestamp.min();
    final query = selectOnly(messages)
      ..addColumns([countExp, firstTsExp])
      ..where(messages.conversationId.equals(conversationId));
    return query.watchSingle().map(
          (row) => (row.read(countExp) ?? 0, row.read(firstTsExp)),
        );
  }

  /// 获取某个会话的 pending 消息（本设备发出且未发送成功）
  Future<List<Message>> getPendingMessages(String conversationId) async {
    return (select(messages)
      ..where((m) =>
          m.conversationId.equals(conversationId) &
          m.status.equals('pending') &
          m.isMe.equals(true))
      ..orderBy([(m) => OrderingTerm.asc(m.timestamp)]))
        .get();
  }

  /// 更新消息状态
  Future<void> updateMessageStatus(String messageId, String status) async {
    await (update(messages)..where((m) => m.id.equals(messageId)))
        .write(MessagesCompanion(status: Value(status)));
  }

  /// 更新消息的本地文件路径（启动时的失效路径修复用）
  Future<void> updateMessageFilePath(String messageId, String filePath) async {
    await (update(messages)..where((m) => m.id.equals(messageId)))
        .write(MessagesCompanion(filePath: Value(filePath)));
  }

  /// 所有带本地文件路径的消息（启动时做失效路径修复）
  Future<List<Message>> getMessagesWithFilePath() {
    return (select(messages)..where((m) => m.filePath.isNotNull())).get();
  }

  /// 更新会话展示名
  Future<void> updateConversationDisplayName(
    String conversationId,
    String displayName,
  ) async {
    await (update(conversations)..where((c) => c.id.equals(conversationId)))
        .write(ConversationsCompanion(displayName: Value(displayName)));
  }

  /// 未读数 +1（使用 SQL 原子自增，避免并发收消息时计数丢失）
  Future<void> incrementUnreadCount(String conversationId) async {
    // 用 drift 的 update API 做原子自增（生成 unread_count = unread_count + 1），
    // 而不是 customStatement 裸 SQL——裸 SQL 不会触发 watch 流刷新，
    // 会导致未读数总比实际慢一条消息才更新。
    await (update(conversations)..where((c) => c.id.equals(conversationId)))
        .write(
      ConversationsCompanion.custom(
        unreadCount: conversations.unreadCount + const Constant(1),
      ),
    );
  }

  /// 已读群会话时剥离摘要里的 [有人@我] 前缀（写入方：GroupService
  /// 被@时加的前缀，见 kMentionedMePrefix）
  Future<void> clearMentionedMePrefix(String conversationId) async {
    final row = await (select(conversations)
          ..where((c) => c.id.equals(conversationId)))
        .getSingleOrNull();
    final preview = row?.lastMessagePreview;
    if (preview == null || !preview.startsWith(kMentionedMePrefix)) return;
    await (update(conversations)..where((c) => c.id.equals(conversationId)))
        .write(ConversationsCompanion(
      lastMessagePreview:
          Value(preview.substring(kMentionedMePrefix.length)),
    ));
  }

  /// 清空未读数
  Future<void> clearUnreadCount(String conversationId) async {
    await (update(conversations)..where((c) => c.id.equals(conversationId)))
        .write(const ConversationsCompanion(unreadCount: Value(0)));
  }

  /// 删除会话及其所有消息
  Future<void> deleteConversation(String conversationId) async {
    await (delete(messages)..where((m) => m.conversationId.equals(conversationId))).go();
    await (delete(conversations)..where((c) => c.id.equals(conversationId))).go();
  }

  /// 删除单条消息
  Future<void> deleteMessage(String messageId) async {
    await (delete(messages)..where((m) => m.id.equals(messageId))).go();
  }

  /// 清空某个会话的所有消息
  Future<void> clearConversationMessages(String conversationId) async {
    await (delete(messages)..where((m) => m.conversationId.equals(conversationId))).go();
    await (update(conversations)..where((c) => c.id.equals(conversationId)))
        .write(const ConversationsCompanion(
      lastMessageId: Value(null),
      lastMessagePreview: Value(null),
      unreadCount: Value(0),
    ));
  }

  /// 按 id 取单条消息
  Future<Message?> getMessageById(String messageId) async {
    return (select(messages)..where((m) => m.id.equals(messageId)))
        .getSingleOrNull();
  }

  /// 按关键字搜索消息内容/文件名（全局，不匹配会话 ID）。
  /// 用于按会话分组展示搜索结果。
  Future<List<Message>> searchMessageContents(String keyword) async {
    final pattern = '%$keyword%';
    return (select(messages)
          ..where((m) => m.content.like(pattern) | m.fileName.like(pattern))
          ..orderBy([(m) => OrderingTerm.desc(m.timestamp)]))
        .get();
  }

  /// 按关键字搜索消息内容（全局）
  Future<List<Message>> searchMessages(String keyword) async {
    final pattern = '%$keyword%';
    return (select(messages)
          ..where((m) =>
              m.content.like(pattern) |
              m.fileName.like(pattern) |
              m.conversationId.like(pattern))
          ..orderBy([(m) => OrderingTerm.desc(m.timestamp)]))
        .get();
  }

  /// 插入或更新已知设备
  Future<void> upsertKnownDevice(KnownDevicesCompanion companion) async {
    await into(knownDevices).insertOnConflictUpdate(companion);
  }

  /// 获取单个已知设备（含信任信息：publicKey / trustState）
  Future<KnownDevice?> getKnownDevice(String deviceId) {
    return (select(knownDevices)..where((d) => d.id.equals(deviceId)))
        .getSingleOrNull();
  }

  /// 更新设备备注名（null = 清除备注，恢复显示对方昵称）
  Future<void> updateKnownDeviceRemark(String deviceId, String? remark) async {
    await (update(knownDevices)..where((d) => d.id.equals(deviceId)))
        .write(KnownDevicesCompanion(remark: Value(remark)));
  }

  /// 更新设备的信任信息（认证通过 / 接受新身份时调用）
  Future<void> updateKnownDeviceTrust(
    String deviceId, {
    String? publicKey,
    String? trustState,
    int? firstTrustedAt,
    int? verifiedAt,
  }) async {
    await (update(knownDevices)..where((d) => d.id.equals(deviceId))).write(
      KnownDevicesCompanion(
        publicKey: publicKey != null ? Value(publicKey) : const Value.absent(),
        trustState:
            trustState != null ? Value(trustState) : const Value.absent(),
        firstTrustedAt: firstTrustedAt != null
            ? Value(firstTrustedAt)
            : const Value.absent(),
        verifiedAt:
            verifiedAt != null ? Value(verifiedAt) : const Value.absent(),
      ),
    );
  }

  /// 获取所有已知设备，按最近出现时间倒序
  Future<List<KnownDevice>> getAllKnownDevices() async {
    return (select(knownDevices)
          ..orderBy([(d) => OrderingTerm.desc(d.lastSeenAt)]))
        .get();
  }

  /// 删除已知设备
  Future<void> deleteKnownDevice(String deviceId) async {
    await (delete(knownDevices)..where((d) => d.id.equals(deviceId))).go();
  }

  // ---------------------------------------------------------------------------
  // 群聊（群主中心制）
  // ---------------------------------------------------------------------------

  /// 插入或更新群
  Future<void> upsertGroup(GroupsCompanion companion) async {
    await into(groups).insertOnConflictUpdate(companion);
  }

  /// 更新群名（局部更新：upsert 对缺省必填列的 companion 会校验失败）
  Future<void> updateGroupName(String groupId, String name) async {
    await (update(groups)..where((g) => g.groupId.equals(groupId)))
        .write(GroupsCompanion(name: Value(name)));
  }

  /// 按 groupId 取群
  Future<Group?> getGroup(String groupId) {    return (select(groups)..where((g) => g.groupId.equals(groupId)))
        .getSingleOrNull();
  }

  /// 监听群列表，按创建时间倒序
  Stream<List<Group>> watchGroups() {
    return (select(groups)
          ..orderBy([(g) => OrderingTerm.desc(g.createdAt)]))
        .watch();
  }

  /// 群成员关系版本号 +1，返回新值
  Future<int> incrementGroupEpoch(String groupId) async {
    final current = await getGroup(groupId);
    final next = (current?.epoch ?? 0) + 1;
    await (update(groups)..where((g) => g.groupId.equals(groupId)))
        .write(GroupsCompanion(epoch: Value(next)));
    return next;
  }

  /// 分配下一个 groupSeq：lastSeq+1 落库并返回新值。
  /// 读改写非原子，但 drift 在单 isolate 内串行执行查询，群主侧所有
  /// 编号都发生在本 isolate 的事件循环里，因此不会并发分配同一序号。
  Future<int> allocateGroupSeq(String groupId) async {
    final current = await getGroup(groupId);
    final next = (current?.lastSeq ?? 0) + 1;
    await (update(groups)..where((g) => g.groupId.equals(groupId)))
        .write(GroupsCompanion(lastSeq: Value(next)));
    return next;
  }

  /// 删除群（退群时本地清理，消息保留）
  Future<void> deleteGroup(String groupId) async {
    await (delete(groups)..where((g) => g.groupId.equals(groupId))).go();
  }

  /// 全量替换群成员（事务内先删后插）
  Future<void> replaceGroupMembers(
    String groupId,
    List<GroupMembersCompanion> members,
  ) async {
    await transaction(() async {
      await (delete(groupMembers)..where((m) => m.groupId.equals(groupId))).go();
      await batch((b) => b.insertAll(groupMembers, members));
    });
  }

  /// 批量插入群成员（拉人用；同键忽略，幂等）
  Future<void> insertGroupMembers(List<GroupMembersCompanion> members) async {
    await batch((b) => b.insertAll(
          groupMembers,
          members,
          mode: InsertMode.insertOrIgnore,
        ));
  }

  /// 获取群成员，按入群时间正序
  Future<List<GroupMember>> getGroupMembers(String groupId) {
    return (select(groupMembers)
          ..where((m) => m.groupId.equals(groupId))
          ..orderBy([(m) => OrderingTerm.asc(m.joinedAt)]))
        .get();
  }

  /// 监听群成员，按入群时间正序
  Stream<List<GroupMember>> watchGroupMembers(String groupId) {
    return (select(groupMembers)
          ..where((m) => m.groupId.equals(groupId))
          ..orderBy([(m) => OrderingTerm.asc(m.joinedAt)]))
        .watch();
  }

  /// 移除群成员
  Future<void> removeGroupMember(String groupId, String deviceId) async {
    await (delete(groupMembers)
          ..where((m) => m.groupId.equals(groupId) & m.deviceId.equals(deviceId)))
        .go();
  }

  /// 删除群全部成员（退群时本地清理）
  Future<void> deleteGroupMembers(String groupId) async {
    await (delete(groupMembers)..where((m) => m.groupId.equals(groupId))).go();
  }

  /// 是否是群成员（'kicked' 标记行不算成员）
  Future<bool> isGroupMember(String groupId, String deviceId) async {
    final row = await (select(groupMembers)
          ..where((m) => m.groupId.equals(groupId) & m.deviceId.equals(deviceId)))
        .getSingleOrNull();
    return row != null && row.role != 'kicked';
  }

  /// 批量插入扇出台账（同键覆盖，幂等；updatedAt 统一写当前时间）
  Future<void> insertGroupFanout(List<GroupFanoutCompanion> rows) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await batch((b) => b.insertAll(
          groupFanout,
          [for (final r in rows) r.copyWith(updatedAt: Value(now))],
          mode: InsertMode.insertOrReplace,
        ));
  }

  /// 获取所有 pending 扇出项（重试定时器扫描用）
  Future<List<GroupFanoutData>> getPendingGroupFanout() {
    return (select(groupFanout)..where((f) => f.status.equals('pending'))).get();
  }

  /// 获取 stale 的 'sent' 扇出项：超过 [olderThanMs] 未收到送达回执，
  /// 说明帧可能写进了半开连接（假成功），需要降级重发
  Future<List<GroupFanoutData>> getStaleSentGroupFanout(int olderThanMs) {
    final cutoff = DateTime.now().millisecondsSinceEpoch - olderThanMs;
    return (select(groupFanout)
          ..where((f) =>
              f.status.equals('sent') & f.updatedAt.isSmallerThanValue(cutoff)))
        .get();
  }

  /// 'sent' 扇出项降回 'pending'（同时刷新 updatedAt，防止立刻再被判 stale）
  Future<void> downgradeGroupFanoutToPending(
    String groupId,
    int groupSeq,
    String memberDeviceId,
  ) async {
    await (update(groupFanout)
          ..where((f) =>
              f.groupId.equals(groupId) &
              f.groupSeq.equals(groupSeq) &
              f.memberDeviceId.equals(memberDeviceId)))
        .write(GroupFanoutCompanion(
      status: const Value('pending'),
      updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
    ));
  }

  /// 更新扇出项状态（updatedAt 同步刷新）
  Future<void> updateGroupFanoutStatus(
    String groupId,
    int groupSeq,
    String memberDeviceId,
    String status,
  ) async {
    await (update(groupFanout)
          ..where((f) =>
              f.groupId.equals(groupId) &
              f.groupSeq.equals(groupSeq) &
              f.memberDeviceId.equals(memberDeviceId)))
        .write(GroupFanoutCompanion(
      status: Value(status),
      updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
    ));
  }

  /// 删除扇出项（成员 delivered 后调用）
  Future<void> deleteGroupFanout(
    String groupId,
    int groupSeq,
    String memberDeviceId,
  ) async {
    await (delete(groupFanout)
          ..where((f) =>
              f.groupId.equals(groupId) &
              f.groupSeq.equals(groupSeq) &
              f.memberDeviceId.equals(memberDeviceId)))
        .go();
  }

  /// 删除某条消息的全部扇出项
  Future<void> deleteGroupFanoutForSeq(String groupId, int groupSeq) async {
    await (delete(groupFanout)
          ..where((f) => f.groupId.equals(groupId) & f.groupSeq.equals(groupSeq)))
        .go();
  }

  /// 删除某成员的全部扇出台账（踢出/退群清理用）
  Future<void> deleteGroupFanoutForMember(
    String groupId,
    String memberDeviceId,
  ) async {
    await (delete(groupFanout)
          ..where((f) =>
              f.groupId.equals(groupId) &
              f.memberDeviceId.equals(memberDeviceId)))
        .go();
  }

  /// 删除群全部扇出台账（退群时本地清理）
  Future<void> deleteGroupFanoutForGroup(String groupId) async {
    await (delete(groupFanout)..where((f) => f.groupId.equals(groupId))).go();
  }

  /// 扇出台账条数上限：每个 (groupId, memberDeviceId) 只保留 groupSeq
  /// 最新的 [keepLatest] 条，超出删除。对应设计文档"每个成员最多保留
  /// 最近 500 条 / 7 天"的条数维度；7 天维度不单独实现——成员重新上线后
  /// 通过 groupSyncRequest 补拉兜底。
  Future<void> deleteStaleGroupFanout(
    String groupId,
    String memberDeviceId,
    int keepLatest,
  ) async {
    await customStatement(
      'DELETE FROM group_fanout '
      'WHERE group_id = ? AND member_device_id = ? AND group_seq NOT IN ('
      'SELECT group_seq FROM group_fanout '
      'WHERE group_id = ? AND member_device_id = ? '
      'ORDER BY group_seq DESC LIMIT ?)',
      [groupId, memberDeviceId, groupId, memberDeviceId, keepLatest],
    );
  }

  /// 按 (senderDeviceId, clientMsgId) 查群消息（群主侧去重用）。
  /// 群消息以 clientMsgId 作为 messages.id。
  Future<Message?> getGroupMessageByClientMsgId(
    String groupId,
    String senderDeviceId,
    String clientMsgId,
  ) {
    return (select(messages)
          ..where((m) =>
              m.conversationId.equals('group:$groupId') &
              m.senderDeviceId.equals(senderDeviceId) &
              m.id.equals(clientMsgId)))
        .getSingleOrNull();
  }

  /// 按 groupSeq 查群消息（撤回扇出定位、扇出重试取内容用）
  Future<Message?> getGroupMessageBySeq(String groupId, int groupSeq) {
    return (select(messages)
          ..where((m) =>
              m.conversationId.equals('group:$groupId') &
              m.groupSeq.equals(groupSeq)))
        .getSingleOrNull();
  }

  /// 群消息本地最大 groupSeq，无消息为 0
  Future<int> getGroupMaxSeq(String groupId) async {
    final maxExp = messages.groupSeq.max();
    final query = selectOnly(messages)
      ..addColumns([maxExp])
      ..where(messages.conversationId.equals('group:$groupId'));
    final row = await query.getSingle();
    return row.read(maxExp) ?? 0;
  }

  /// 群消息分页：按 groupSeq 倒序返回（最新在前），beforeSeq 取更早一页。
  /// 群消息一律按 groupSeq 排序，不按发送者 timestamp（各端时钟有漂移）。
  Future<List<Message>> getGroupMessagesPageBySeq(
    String groupId, {
    required int limit,
    int? beforeSeq,
  }) {
    final query = select(messages)
      ..where((m) =>
          m.conversationId.equals('group:$groupId') & m.groupSeq.isNotNull());
    if (beforeSeq != null) {
      query.where((m) => m.groupSeq.isSmallerThanValue(beforeSeq));
    }
    query
      ..orderBy([(m) => OrderingTerm.desc(m.groupSeq)])
      ..limit(limit);
    return query.get();
  }

  /// 补拉用：取 groupSeq > afterSeq 的群消息，按 groupSeq 正序，限量
  Future<List<Message>> getGroupMessagesAfterSeq(
    String groupId,
    int afterSeq, {
    int limit = 200,
  }) {
    return (select(messages)
          ..where((m) =>
              m.conversationId.equals('group:$groupId') &
              m.groupSeq.isNotNull() &
              m.groupSeq.isBiggerThanValue(afterSeq))
          ..orderBy([(m) => OrderingTerm.asc(m.groupSeq)])
          ..limit(limit))
        .get();
  }

  /// 监听群会话中 groupSeq >= fromSeq 的消息（实时区域），按 (groupSeq, id) 正序。
  /// 群消息一律按 groupSeq 排序，不按发送者 timestamp（各端时钟有漂移）。
  /// groupSeq 为 null 的消息（如群主侧尚未编号的残留）防御性排除。
  Stream<List<Message>> watchGroupMessagesFrom(String groupId, int fromSeq) {
    return (select(messages)
          ..where((m) =>
              m.conversationId.equals('group:$groupId') &
              m.groupSeq.isNotNull() &
              m.groupSeq.isBiggerOrEqualValue(fromSeq))
          ..orderBy([
            (m) => OrderingTerm.asc(m.groupSeq),
            (m) => OrderingTerm.asc(m.id),
          ]))
        .watch();
  }

  /// 按关键字搜索已知设备
  Future<List<KnownDevice>> searchKnownDevices(String keyword) async {
    final pattern = '%$keyword%';
    return (select(knownDevices)
          ..where((d) =>
              d.displayName.like(pattern) | d.id.like(pattern))
          ..orderBy([(d) => OrderingTerm.desc(d.lastSeenAt)]))
        .get();
  }

  // ---------------------------------------------------------------------------
  // 设备分组（文件夹式，纯本地不同步）
  // ---------------------------------------------------------------------------

  /// 监听设备分组列表，按 sortOrder 升序、创建时间升序
  Stream<List<DeviceGroup>> watchDeviceGroups() {
    return (select(deviceGroups)
          ..orderBy([
            (g) => OrderingTerm.asc(g.sortOrder),
            (g) => OrderingTerm.asc(g.createdAt),
          ]))
        .watch();
  }

  /// 插入或更新设备分组
  Future<void> upsertDeviceGroup(DeviceGroupsCompanion companion) async {
    await into(deviceGroups).insertOnConflictUpdate(companion);
  }

  /// 重命名设备分组（局部更新，参考 updateGroupName）
  Future<void> updateDeviceGroupName(String groupId, String name) async {
    await (update(deviceGroups)..where((g) => g.groupId.equals(groupId)))
        .write(DeviceGroupsCompanion(name: Value(name)));
  }

  /// 删除设备分组：组内设备的 groupId 置 null（成员回落未分组，不删设备）
  Future<void> deleteDeviceGroup(String groupId) async {
    await transaction(() async {
      await (update(knownDevices)..where((d) => d.groupId.equals(groupId)))
          .write(const KnownDevicesCompanion(groupId: Value(null)));
      await (delete(deviceGroups)..where((g) => g.groupId.equals(groupId)))
          .go();
    });
  }

  /// 设置设备所属分组（null = 未分组）
  Future<void> setDeviceGroup(String deviceId, String? groupId) async {
    await (update(knownDevices)..where((d) => d.id.equals(deviceId)))
        .write(KnownDevicesCompanion(groupId: Value(groupId)));
  }

  /// 更新单个分组的 sortOrder（与未分组交换顺序时单侧落库用）
  Future<void> updateDeviceGroupSortOrder(String groupId, int sortOrder) async {
    await (update(deviceGroups)..where((g) => g.groupId.equals(groupId)))
        .write(DeviceGroupsCompanion(sortOrder: Value(sortOrder)));
  }

  /// 交换两个分组的 sortOrder（上移/下移用）
  Future<void> swapGroupOrder(String groupIdA, String groupIdB) async {
    await transaction(() async {
      final a = await (select(deviceGroups)
            ..where((g) => g.groupId.equals(groupIdA)))
          .getSingleOrNull();
      final b = await (select(deviceGroups)
            ..where((g) => g.groupId.equals(groupIdB)))
          .getSingleOrNull();
      if (a == null || b == null) return;
      await (update(deviceGroups)..where((g) => g.groupId.equals(groupIdA)))
          .write(DeviceGroupsCompanion(sortOrder: Value(b.sortOrder)));
      await (update(deviceGroups)..where((g) => g.groupId.equals(groupIdB)))
          .write(DeviceGroupsCompanion(sortOrder: Value(a.sortOrder)));
    });
  }

  static QueryExecutor _openConnection() {
    return LazyDatabase(() async {
      // 数据库统一放应用支持目录：
      // macOS ~/Library/Application Support/cn.wildfirechat.lanchat，
      // 接收的文件仍放 Documents（用户可见），其它数据集中管理。
      final dir = await getApplicationSupportDirectory();
      return NativeDatabase.createInBackground(
        File(p.join(dir.path, 'wflanchat_database.sqlite')),
      );
    });
  }
}

/// 设备的有效显示名：本地备注优先，其次对方广播的昵称
extension KnownDeviceNaming on KnownDevice {
  String get effectiveName =>
      (remark != null && remark!.isNotEmpty) ? remark! : displayName;
}
