import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../l10n/service_strings.dart';
import '../models/online_device.dart';
import '../protocol/protocol.dart';
import '../utils/conversation_preview.dart';
import '../utils/group_system_message.dart';
import '../utils/logger.dart';
import '../utils/mention_utils.dart';
import 'chat_service.dart';
import 'content_filter_service.dart';
import 'database.dart';
import 'file_storage_service.dart';

/// 群聊服务（群主中心制）
///
/// 结构仿 [CallService]：init 时订阅 [ChatService.groupEventStream] 按
/// frameType 分发，发送走 [ChatService.sendGroupFrame] 传输原语，自己的
/// StreamController 向 UI 暴露群列表快照。
///
/// 单写者原则：群主是群状态和消息流转的唯一中心——成员关系只有群主能改，
/// 消息只由群主编号（groupSeq）和扇出。群消息一律按 groupSeq 排序分页，
/// 显示用时间以群主侧 serverTimestamp 为准（各成员本机时钟有漂移）。
class GroupService {
  final _log = Logger('GroupService');
  final ChatService _chatService;
  final AppDatabase _db;
  final FileStorageService _fileStorageService = FileStorageService();

  /// 内存缓存：启动时从 DB 加载，变更后从 DB 重载
  final Map<String, Group> _groups = {};
  final Map<String, List<GroupMember>> _members = {};

  /// 群列表快照流：群/成员变化时推新快照（按 createdAt 倒序）
  final _groupsController = StreamController<List<Group>>.broadcast();
  Stream<List<Group>> get groupsStream => _groupsController.stream;

  StreamSubscription<Map<String, dynamic>>? _groupEventSubscription;

  /// 在线设备订阅：成员上线时补推 groupMeta（改名/成员变更不再因离线丢失）
  StreamSubscription<List<OnlineDevice>>? _onlineDevicesSubscription;
  Set<String> _prevOnlineIds = {};

  /// 群主侧扇出重试定时器（仿 ChatService 的 10s 重试模式）
  Timer? _fanoutRetryTimer;
  static const Duration _fanoutRetryInterval = Duration(seconds: 10);

  /// 扇出台账条数上限：每个成员最多保留最近 500 条（台账与存储策略；
  /// 7 天维度不单独实现，靠成员补拉兜底）
  static const int _maxFanoutPerMember = 500;

  /// 群上行消息确认超时：发出去超过该时长仍是 pending（没等到群主编号
  /// 扇回）即置 failed——覆盖"帧写入半开连接不报错"的假成功场景
  static const Duration _uplinkConfirmTimeout = Duration(seconds: 15);

  /// 扇出 'sent' 回执超时：超过该时长未收到成员送达回执即降回 pending
  /// 重发——覆盖扇出帧写半开连接假成功的场景
  static const Duration _fanoutSentTimeout = Duration(seconds: 30);

  bool _disposed = false;

  GroupService({
    required ChatService chatService,
    required AppDatabase db,
  })  : _chatService = chatService,
        _db = db;

  String get _myDeviceId => _chatService.myDeviceInfo.deviceId;

  /// 群会话 id 约定：`group:<groupId>`
  static String conversationIdOf(String groupId) => 'group:$groupId';

  /// 当前群列表快照（按 createdAt 倒序）
  List<Group> get groups {
    final list = _groups.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(list);
  }

  /// 某群的成员列表快照（按入群时间正序）
  List<GroupMember> groupMembers(String groupId) =>
      List.unmodifiable(_members[groupId] ?? const <GroupMember>[]);

  /// 初始化：从 DB 加载群缓存，订阅群聊事件流，启动扇出重试定时器
  ///（需在 ChatService.init 之后调用）
  Future<void> init() async {
    final groups = await _db.select(_db.groups).get();
    for (final group in groups) {
      _groups[group.groupId] = group;
      _members[group.groupId] = await _db.getGroupMembers(group.groupId);
    }
    _groupEventSubscription ??=
        _chatService.groupEventStream.listen(_onGroupEvent);
    _onlineDevicesSubscription ??=
        _chatService.onlineDevicesStream.listen(_onOnlineDevicesChanged);
    _fanoutRetryTimer =
        Timer.periodic(_fanoutRetryInterval, (_) => _periodicMaintenance());
    _emitGroups();
    _log.i('init: loaded ${groups.length} groups');
  }

  /// 成员上线补推：有新上线设备时，对我是群主且该设备是成员的每个群，
  /// 补推一次 groupMeta——改名/成员变更/邀请在对方离线期间错过时靠这个兜底。
  void _onOnlineDevicesChanged(List<OnlineDevice> devices) {
    final currentIds = devices.map((d) => d.deviceId).toSet();
    final newIds = currentIds.difference(_prevOnlineIds);
    _prevOnlineIds = currentIds;
    if (newIds.isEmpty) return;

    for (final deviceId in newIds) {
      for (final entry in _groups.entries) {
        final group = entry.value;
        if (group.ownerDeviceId != _myDeviceId) continue;
        final isMember =
            (_members[group.groupId] ?? const <GroupMember>[]).any(
          (m) => m.deviceId == deviceId && m.role != 'kicked',
        );
        if (!isMember) continue;
        _log.i('_onOnlineDevicesChanged: $deviceId 上线，补推 meta（${group.name}）');
        unawaited(_pushGroupMetaTo(group.groupId, deviceId));
      }
    }
  }

  /// 向单个成员推送 groupMeta（[_pushGroupMeta] 的单目标版本）
  Future<void> _pushGroupMetaTo(String groupId, String deviceId) async {
    final group = _groups[groupId];
    final members = _members[groupId];
    if (group == null || members == null) return;
    try {
      await _chatService.sendGroupFrame(
        deviceId,
        buildGroupMetaFrame(
          group: _groupToMap(group),
          members: _membersToMaps(members),
          epoch: group.epoch,
          lastSeq: group.lastSeq,
        ),
      );
    } catch (e) {
      _log.d('_pushGroupMetaTo: to $deviceId failed: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // 群管理
  // ---------------------------------------------------------------------------

  /// 创建群：本地建群（自己是 owner，epoch=1，lastSeq=0），逐个发 groupInvite
  Future<Group> createGroup(String name, List<String> memberDeviceIds) async {
    final groupId = const Uuid().v4();
    final now = DateTime.now().millisecondsSinceEpoch;
    _log.i('createGroup: name=$name, members=${memberDeviceIds.length}');

    await _db.upsertGroup(GroupsCompanion(
      groupId: Value(groupId),
      name: Value(name),
      ownerDeviceId: Value(_myDeviceId),
      epoch: const Value(1),
      lastSeq: const Value(0),
      createdAt: Value(now),
    ));

    final targetIds = LinkedHashSet<String>.from(memberDeviceIds)
      ..remove(_myDeviceId);
    await _db.replaceGroupMembers(groupId, [
      GroupMembersCompanion(
        groupId: Value(groupId),
        deviceId: Value(_myDeviceId),
        role: const Value('owner'),
        joinedAt: Value(now),
      ),
      for (final id in targetIds)
        GroupMembersCompanion(
          groupId: Value(groupId),
          deviceId: Value(id),
          role: const Value('member'),
          joinedAt: Value(now),
        ),
    ]);
    await _reloadGroup(groupId);

    // 群会话行：displayName = 群名，复用 conversations 的摘要/未读机制
    await _db.upsertConversation(ConversationsCompanion(
      id: Value(conversationIdOf(groupId)),
      displayName: Value(name),
      updatedAt: Value(now),
    ));

    final group = _groups[groupId]!;
    final groupMap = _groupToMap(group);
    final memberMaps = _membersToMaps(_members[groupId]!);
    for (final id in targetIds) {
      try {
        await _chatService.sendGroupFrame(
          id,
          buildGroupInviteFrame(
            group: groupMap,
            members: memberMaps,
            epoch: group.epoch,
          ),
        );
      } catch (e) {
        // 离线成员收不到 invite，等其上线后由 groupMeta/重连推送兜底
        _log.w('createGroup: invite to $id failed: $e');
      }
    }

    // 建群系统消息：编号扇出，成员端按各自语言渲染"群聊已创建"
    await _ingestSystemMessage(groupId, encodeGroupSystemMessage('created'));

    _emitGroups();
    return group;
  }

  /// 踢出成员（仅群主）：removeGroupMember → epoch+1 →
  /// 推 groupMeta 给其余成员 + 发 groupKicked 给被踢者
  Future<void> kickMember(String groupId, String deviceId) async {
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != _myDeviceId) {
      _log.w('kickMember: not owner of $groupId');
      return;
    }
    _log.i('kickMember: group=$groupId, member=$deviceId');

    final kickedName = await _resolveDisplayName(deviceId);
    await _db.removeGroupMember(groupId, deviceId);
    // 清掉被踢者的扇出台账：不再向其补发，重试定时器也不再扫到
    await _db.deleteGroupFanoutForMember(groupId, deviceId);
    await _db.incrementGroupEpoch(groupId);
    await _reloadGroup(groupId);

    // 移出系统消息：被踢者已不在成员表，不会收到（他走 groupKicked 通知）
    await _ingestSystemMessage(
        groupId, encodeGroupSystemMessage('kicked', name: kickedName));

    await _pushGroupMeta(groupId, exclude: {deviceId});
    try {
      await _chatService.sendGroupFrame(
        deviceId,
        buildGroupKickedFrame(groupId: groupId),
      );
    } catch (e) {
      _log.w('kickMember: notify $deviceId failed: $e');
    }
    _emitGroups();
  }

  /// 退群：发 groupLeave 给群主，本地删群（groups/members/fanout，消息保留）
  Future<void> leaveGroup(String groupId) async {
    final group = _groups[groupId];
    if (group == null) {
      _log.w('leaveGroup: unknown group $groupId');
      return;
    }
    _log.i('leaveGroup: group=$groupId');

    if (group.ownerDeviceId != _myDeviceId) {
      try {
        await _chatService.sendGroupFrame(
          group.ownerDeviceId,
          buildGroupLeaveFrame(groupId: groupId),
        );
      } catch (e) {
        _log.w('leaveGroup: notify owner failed: $e');
      }
    } else {
      // v1 不做群主迁移：群主退群只删本地数据，群在其他成员处冻结
      _log.w('leaveGroup: owner leaves, group $groupId freezes remotely');
    }

    await _db.deleteGroup(groupId);
    await _db.deleteGroupMembers(groupId);
    await _db.deleteGroupFanoutForGroup(groupId);
    _groups.remove(groupId);
    _members.remove(groupId);
    _emitGroups();
  }

  /// 改群名（仅群主）：upsert + epoch+1 → 推 groupMeta
  Future<void> renameGroup(String groupId, String name) async {
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != _myDeviceId) {
      _log.w('renameGroup: not owner of $groupId');
      return;
    }
    _log.i('renameGroup: group=$groupId, name=$name');

    await _db.updateGroupName(groupId, name);
    await _db.incrementGroupEpoch(groupId);
    await _db.updateConversationDisplayName(conversationIdOf(groupId), name);
    await _reloadGroup(groupId);

    await _pushGroupMeta(groupId);
    _emitGroups();
  }

  /// 拉人（仅群主）：插入新成员 → epoch+1 → 给新成员逐个发 groupInvite
  ///（带最新 members/epoch）→ 给老成员推 groupMeta → 给每个新成员推送
  /// 最近历史（复用 groupSyncResponse 机制，afterSeq=0 起每页 200 条，
  /// 超过一页时新成员侧的"满页续拉"逻辑会补齐）。
  /// 已在群里的 deviceId 跳过（幂等）。
  Future<void> addMembers(String groupId, List<String> deviceIds) async {
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != _myDeviceId) {
      _log.w('addMembers: not owner of $groupId');
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final newIds = <String>[];
    for (final id in LinkedHashSet<String>.from(deviceIds)) {
      if (id == _myDeviceId) continue;
      if (await _db.isGroupMember(groupId, id)) continue; // 幂等：已在群跳过
      newIds.add(id);
    }
    if (newIds.isEmpty) {
      _log.d('addMembers: no new members for $groupId');
      return;
    }
    _log.i('addMembers: group=$groupId, new=${newIds.length}');

    await _db.insertGroupMembers([
      for (final id in newIds)
        GroupMembersCompanion(
          groupId: Value(groupId),
          deviceId: Value(id),
          role: const Value('member'),
          joinedAt: Value(now),
        ),
    ]);
    await _db.incrementGroupEpoch(groupId);
    await _reloadGroup(groupId);

    final updated = _groups[groupId]!;
    final groupMap = _groupToMap(updated);
    final memberMaps = _membersToMaps(_members[groupId]!);

    // 新成员：invite 含全量状态，凭它即可重建群信息
    for (final id in newIds) {
      try {
        await _chatService.sendGroupFrame(
          id,
          buildGroupInviteFrame(
            group: groupMap,
            members: memberMaps,
            epoch: updated.epoch,
          ),
        );
      } catch (e) {
        _log.w('addMembers: invite to $id failed: $e');
      }
    }

    // 老成员：推 groupMeta 全量同步
    await _pushGroupMeta(groupId, exclude: newIds.toSet());

    // 加入系统消息（先于历史推送 ingest，新成员的历史里也会带上这条）
    final names = <String>[
      for (final id in newIds) await _resolveDisplayName(id),
    ];
    await _ingestSystemMessage(
        groupId, encodeGroupSystemMessage('joined', names: names));

    // 新成员历史：afterSeq=0 起推最近一页（200 条）；
    // 超过一页时新成员侧收到满页响应会发 syncRequest 续拉
    for (final id in newIds) {
      try {
        await _sendGroupHistory(id, groupId, 0);
      } catch (e) {
        _log.w('addMembers: history to $id failed: $e');
      }
    }

    _emitGroups();
  }

  // ---------------------------------------------------------------------------
  // 发消息（成员路径）
  // ---------------------------------------------------------------------------

  /// 发群文本消息：本地落 pending → 发 groupMsg 给群主。
  /// 群主离线时 UI 层禁止发送，这里处理竞态（群主刚掉线、状态还没更新）：
  /// 发送抛错立即置 failed；帧写入半开连接不报错的情况由
  /// [_sweepStaleUplinks] 超时扫描兜底置 failed，用户可手动重发。
  /// 群主本人发送时走本地 ingest 直接编号扇出。
  Future<void> sendGroupText(
    String groupId,
    String text, {
    String? replyToMessageId,
    List<String>? mentions,
  }) async {
    final group = _groups[groupId];
    if (group == null) {
      _log.w('sendGroupText: unknown group $groupId');
      throw StateError('unknown group');
    }

    final clientMsgId = const Uuid().v4();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    _log.i('sendGroupText: group=$groupId, clientMsgId=$clientMsgId');

    await _db.insertMessage(MessagesCompanion(
      id: Value(clientMsgId),
      conversationId: Value(conversationIdOf(groupId)),
      senderDeviceId: Value(_myDeviceId),
      isMe: const Value(true),
      type: const Value('text'),
      content: Value(text),
      replyToMessageId: Value(replyToMessageId),
      mentions: Value(mentions != null && mentions.isNotEmpty
          ? jsonEncode(mentions)
          : null),
      status: const Value('pending'),
      timestamp: Value(timestamp),
    ));
    await _updateGroupConversationPreview(groupId, text, timestamp);

    if (group.ownerDeviceId == _myDeviceId) {
      // 群主发消息 = 本地 ingest：编号落库 + 扇出，无需过网络
      await _ingestGroupMessage(
        groupId: groupId,
        senderDeviceId: _myDeviceId,
        clientMsgId: clientMsgId,
        timestamp: timestamp,
        text: text,
        replyToMessageId: replyToMessageId,
        mentions: mentions,
      );
      return;
    }

    try {
      await _chatService.sendGroupFrame(
        group.ownerDeviceId,
        buildGroupMsgFrame(
          groupId: groupId,
          senderDeviceId: _myDeviceId,
          clientMsgId: clientMsgId,
          timestamp: timestamp,
          text: text,
          replyToMessageId: replyToMessageId,
          mentions: mentions,
        ),
      );
    } catch (e) {
      _log.w('sendGroupText: send to owner failed: $e');
      await _db.updateMessageStatus(clientMsgId, 'failed');
    }
  }

  /// 发群图片消息（[filePath] 为已压缩的图片路径），语义同 [sendGroupText]
  Future<void> sendGroupImage(
    String groupId,
    String filePath, {
    String? replyToMessageId,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      _log.e('sendGroupImage: file not found $filePath');
      return;
    }
    await _sendGroupMedia(
      groupId: groupId,
      type: 'image',
      sourcePath: filePath,
      fileName: p.basename(filePath),
      fileSize: await file.length(),
      replyToMessageId: replyToMessageId,
    );
  }

  /// 发群文件消息（大小限制 45MB 由 UI 层校验，这里不重复拦截）
  Future<void> sendGroupFile(
    String groupId,
    String filePath,
    String fileName,
    int fileSize, {
    String? replyToMessageId,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      _log.e('sendGroupFile: file not found $filePath');
      return;
    }
    await _sendGroupMedia(
      groupId: groupId,
      type: 'file',
      sourcePath: filePath,
      fileName: fileName,
      fileSize: fileSize,
      replyToMessageId: replyToMessageId,
    );
  }

  /// 发群语音消息（[durationSec] 为录音时长秒数），语义同 [sendGroupImage]
  Future<void> sendGroupAudio(
    String groupId,
    String filePath,
    int durationSec, {
    String? replyToMessageId,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      _log.e('sendGroupAudio: file not found $filePath');
      return;
    }
    await _sendGroupMedia(
      groupId: groupId,
      type: 'audio',
      sourcePath: filePath,
      fileName: p.basename(filePath),
      fileSize: await file.length(),
      audioDurationSeconds: durationSec,
      replyToMessageId: replyToMessageId,
    );
  }

  /// 群媒体消息发送（群主存储转发）：先把源文件拷进群会话目录拿本地
  /// filePath（与 1:1 的 _sendMediaMessage 一致）→ 本地落 pending →
  /// 成员读字节发 groupMsg（payload + 媒体元数据）给群主；群主本人走本地
  /// ingest。失败置 failed，半开连接的假成功由 [_sweepStaleUplinks] 兜底。
  Future<void> _sendGroupMedia({
    required String groupId,
    required String type, // 'image' | 'file' | 'audio'
    required String sourcePath,
    required String fileName,
    required int fileSize,
    int? audioDurationSeconds,
    int? folderFileCount,
    String? replyToMessageId,
  }) async {
    final group = _groups[groupId];
    if (group == null) {
      _log.w('_sendGroupMedia: unknown group $groupId');
      throw StateError('unknown group');
    }

    final clientMsgId = const Uuid().v4();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    _log.i('_sendGroupMedia: type=$type, group=$groupId, '
        'clientMsgId=$clientMsgId, file=$fileName, size=$fileSize');

    final conversationId = conversationIdOf(groupId);
    final localPath = await _fileStorageService.copyFileToConversation(
      conversationId,
      sourcePath,
    );

    await _db.insertMessage(MessagesCompanion(
      id: Value(clientMsgId),
      conversationId: Value(conversationId),
      senderDeviceId: Value(_myDeviceId),
      isMe: const Value(true),
      type: Value(type),
      content: Value(type == 'folder'
          ? jsonEncode({
              'c': folderFileCount ?? 0,
              if (fileSize > 0) 't': fileSize,
            })
          : fileName),
      fileName: Value(fileName),
      fileSize: Value(fileSize),
      audioDurationSeconds: Value(audioDurationSeconds),
      filePath: Value(localPath),
      replyToMessageId: Value(replyToMessageId),
      status: const Value('pending'),
      timestamp: Value(timestamp),
    ));
    await _updateGroupConversationPreview(
      groupId,
      _mediaPreviewMarker(type, fileName),
      timestamp,
    );

    if (group.ownerDeviceId == _myDeviceId) {
      // 群主发消息 = 本地 ingest：编号落库 + 扇出，无需过网络
      await _ingestGroupMessage(
        groupId: groupId,
        senderDeviceId: _myDeviceId,
        clientMsgId: clientMsgId,
        timestamp: timestamp,
        text: fileName,
        replyToMessageId: replyToMessageId,
        type: type,
        fileName: fileName,
        fileSize: fileSize,
        audioDurationSeconds: audioDurationSeconds,
        folderFileCount: folderFileCount,
        filePath: localPath,
      );
      return;
    }

    try {
      final bytes = await File(localPath).readAsBytes();
      await _chatService.sendGroupFrame(
        group.ownerDeviceId,
        buildGroupMsgFrame(
          groupId: groupId,
          senderDeviceId: _myDeviceId,
          clientMsgId: clientMsgId,
          timestamp: timestamp,
          text: fileName,
          replyToMessageId: replyToMessageId,
          msgType: type,
          fileName: fileName,
          fileSize: fileSize,
          audioDurationSeconds: audioDurationSeconds,
          folderFileCount: folderFileCount,
          payload: bytes,
        ),
      );
    } catch (e) {
      _log.w('_sendGroupMedia: send to owner failed: $e');
      await _db.updateMessageStatus(clientMsgId, 'failed');
    }
  }

  /// 群消息会话摘要标记：不落具体语言文本，UI 展示时按当前语言解析
  ///（见 utils/conversation_preview.dart）。图片/语音不带文件名，
  /// 文件带文件名（不含路径）
  /// 从文件夹消息的 content JSON 里取文件数；解析失败按 0 处理
  int _folderCount(String? content) {
    if (content == null || content.isEmpty) return 0;
    try {
      final map = jsonDecode(content) as Map<String, dynamic>;
      return (map['c'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  String _mediaPreviewMarker(String type, String fileName) {
    final baseName = fileName.split('/').last.split('\\').last;
    return switch (type) {
      'image' => previewMarkerImage(),
      'audio' => previewMarkerAudio(),
      _ => previewMarkerFile(baseName),
    };
  }

  /// 会话摘要标记：系统消息存结构化标记（展示时按本端语言渲染），
  /// 媒体用类型标记，文本原样
  String _previewText(String msgType, String text, String? fileName) {
    if (msgType == 'system') {
      return previewMarkerGroupSystem(text);
    }
    if (msgType == 'text') return text;
    return _mediaPreviewMarker(msgType, fileName ?? text);
  }

  /// 转发消息到群会话：按类型分发到对应的群发送方法。
  /// call/system/已撤回或关键字段缺失时记日志跳过。
  Future<void> forwardGroupMessage(Message message, String groupId) async {
    _log.i('forwardGroupMessage: ${message.id} (type=${message.type}) to $groupId');
    switch (message.type) {
      case 'text':
        final text = message.content;
        if (text == null || text.isEmpty) {
          _log.w('forwardGroupMessage: text message ${message.id} has no content');
          return;
        }
        await sendGroupText(groupId, text);
        return;
      case 'image':
      case 'file':
      case 'audio':
        if (message.status == 'recalled') {
          _log.w('forwardGroupMessage: message ${message.id} recalled, skip');
          return;
        }
        final path = message.filePath;
        if (path == null || !await File(path).exists()) {
          _log.w('forwardGroupMessage: media ${message.id} file missing');
          return;
        }
        if (message.type == 'image') {
          await sendGroupImage(groupId, path);
        } else if (message.type == 'audio') {
          await sendGroupAudio(
            groupId,
            path,
            message.audioDurationSeconds ?? 0,
          );
        } else {
          await sendGroupFile(
            groupId,
            path,
            message.fileName ?? path.split('/').last,
            message.fileSize ?? await File(path).length(),
          );
        }
        return;
      default:
        _log.w('forwardGroupMessage: type ${message.type} not supported');
    }
  }

  /// 手动重发失败的群上行消息：重置 pending 再发一次，失败回到 failed。
  /// 群主侧按 clientMsgId 去重，重复到达不会重复编号。
  Future<void> retryGroupMessage(Message message) async {
    if (!message.isMe || message.status != 'failed') return;
    final conversationId = message.conversationId;
    if (!conversationId.startsWith('group:')) return;
    final groupId = conversationId.substring(6);
    final group = _groups[groupId];
    if (group == null) {
      _log.w('retryGroupMessage: unknown group $groupId');
      return;
    }

    await _db.updateMessageStatus(message.id, 'pending');
    try {
      // 媒体消息重发要带 payload 与媒体元数据，否则群主会按纯文本编号
      final isMedia = message.type == 'image' ||
          message.type == 'file' ||
          message.type == 'audio' ||
          message.type == 'folder';
      List<int>? payload;
      if (isMedia) {
        final path = message.filePath;
        if (path == null) {
          _log.w('retryGroupMessage: media ${message.id} has no filePath');
          await _db.updateMessageStatus(message.id, 'failed');
          return;
        }
        payload = await File(path).readAsBytes();
      }
      await _chatService.sendGroupFrame(
        group.ownerDeviceId,
        buildGroupMsgFrame(
          groupId: groupId,
          senderDeviceId: _myDeviceId,
          clientMsgId: message.id,
          timestamp: message.timestamp,
          text: message.type == 'text' || message.type == 'system'
              ? (message.content ?? '')
              : (message.fileName ?? ''),
          replyToMessageId: message.replyToMessageId,
          msgType: isMedia ? message.type : null,
          fileName: message.fileName,
          fileSize: message.fileSize,
          audioDurationSeconds: message.audioDurationSeconds,
          folderFileCount:
              message.type == 'folder' ? _folderCount(message.content) : null,
          payload: payload,
        ),
      );
      _log.i('retryGroupMessage: resent ${message.id}');
    } catch (e) {
      _log.w('retryGroupMessage: resend failed: $e');
      await _db.updateMessageStatus(message.id, 'failed');
    }
  }

  // ---------------------------------------------------------------------------
  // 撤回
  // ---------------------------------------------------------------------------

  /// 撤回群消息（仅消息作者）：发 groupRecall 给群主；
  /// 群主撤回自己的消息走本地处理
  Future<void> recallGroupMessage(String groupId, String clientMsgId) async {
    final group = _groups[groupId];
    if (group == null) {
      _log.w('recallGroupMessage: unknown group $groupId');
      return;
    }
    final message = await _db.getMessageById(clientMsgId);
    if (message == null ||
        message.conversationId != conversationIdOf(groupId)) {
      _log.w('recallGroupMessage: message $clientMsgId not found in $groupId');
      return;
    }
    if (message.senderDeviceId != _myDeviceId) {
      _log.w('recallGroupMessage: only the author can recall $clientMsgId');
      return;
    }
    _log.i('recallGroupMessage: group=$groupId, clientMsgId=$clientMsgId');

    if (group.ownerDeviceId == _myDeviceId) {
      await _handleGroupRecall(_myDeviceId, {
        'groupId': groupId,
        'clientMsgId': clientMsgId,
      });
      return;
    }
    try {
      await _chatService.sendGroupFrame(
        group.ownerDeviceId,
        buildGroupRecallFrame(groupId: groupId, clientMsgId: clientMsgId),
      );
    } catch (e) {
      _log.w('recallGroupMessage: send to owner failed: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // 事件分发
  // ---------------------------------------------------------------------------

  void _onGroupEvent(Map<String, dynamic> event) {
    final from = event['fromDeviceId'] as String?;
    final frameType = event['frameType'] as String?;
    if (from == null || frameType == null) return;
    _log.d('_onGroupEvent: from=$from, type=$frameType');

    switch (frameType) {
      case 'groupInvite':
        unawaited(_handleGroupStateFrame(from, event, isInvite: true));
        break;
      case 'groupMeta':
        unawaited(_handleGroupStateFrame(from, event, isInvite: false));
        break;
      case 'groupKicked':
        unawaited(_handleGroupKicked(from, event));
        break;
      case 'groupLeave':
        unawaited(_handleGroupLeave(from, event));
        break;
      case 'groupMsg':
        unawaited(_handleGroupMsg(from, event));
        break;
      case 'groupMsgFanout':
        unawaited(_handleGroupMsgFanout(from, event));
        break;
      case 'groupReceipt':
        unawaited(_handleGroupReceipt(from, event));
        break;
      case 'groupRecall':
        unawaited(_handleGroupRecall(from, event));
        break;
      case 'groupRecallFanout':
        unawaited(_handleGroupRecallFanout(from, event));
        break;
      case 'groupSyncRequest':
        unawaited(_handleGroupSyncRequest(from, event));
        break;
      case 'groupSyncResponse':
        unawaited(_handleGroupSyncResponse(from, event));
        break;
    }
  }

  // ---------------------------------------------------------------------------
  // 帧处理：群状态（invite / meta）
  // ---------------------------------------------------------------------------

  /// 收 groupInvite / groupMeta：全量状态重建。
  /// 只接受来自群主的消息；meta 要求 epoch 更大，invite 允许同 epoch 幂等。
  Future<void> _handleGroupStateFrame(
    String from,
    Map<String, dynamic> event, {
    required bool isInvite,
  }) async {
    final groupMap = event['group'] as Map<String, dynamic>?;
    if (groupMap == null) {
      _log.w('_handleGroupStateFrame: missing group from $from');
      return;
    }
    final groupId = groupMap['groupId'] as String?;
    final name = groupMap['name'] as String?;
    final ownerDeviceId = groupMap['ownerDeviceId'] as String?;
    final epoch = _asInt(event['epoch']) ?? _asInt(groupMap['epoch']);
    final lastSeq = _asInt(event['lastSeq']) ?? _asInt(groupMap['lastSeq']) ?? 0;
    if (groupId == null || name == null || ownerDeviceId == null || epoch == null) {
      _log.w('_handleGroupStateFrame: invalid frame from $from');
      return;
    }
    if (ownerDeviceId != from) {
      _log.w('_handleGroupStateFrame: not from owner ($ownerDeviceId), drop');
      return;
    }
    final existing = _groups[groupId];
    if (existing != null &&
        (epoch < existing.epoch || (!isInvite && epoch == existing.epoch))) {
      _log.d('_handleGroupStateFrame: stale epoch $epoch <= ${existing.epoch}, drop');
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    _log.i('_handleGroupStateFrame: ${isInvite ? 'invite' : 'meta'} '
        'group=$groupId, epoch=$epoch');

    await _db.upsertGroup(GroupsCompanion(
      groupId: Value(groupId),
      name: Value(name),
      ownerDeviceId: Value(ownerDeviceId),
      epoch: Value(epoch),
      lastSeq: Value(lastSeq),
      createdAt: Value(existing?.createdAt ?? now),
    ));

    final membersRaw = event['members'] as List<dynamic>? ?? const [];
    final members = <GroupMembersCompanion>[];
    for (final raw in membersRaw) {
      if (raw is! Map) continue;
      final deviceId = raw['deviceId'] as String?;
      if (deviceId == null) continue;
      members.add(GroupMembersCompanion(
        groupId: Value(groupId),
        deviceId: Value(deviceId),
        role: Value(raw['role'] as String? ?? 'member'),
        joinedAt: Value(_asInt(raw['joinedAt']) ?? now),
      ));
    }
    // 兜底：成员列表里必须包含自己
    if (!members.any((m) => m.deviceId.value == _myDeviceId)) {
      members.add(GroupMembersCompanion(
        groupId: Value(groupId),
        deviceId: Value(_myDeviceId),
        role: const Value('member'),
        joinedAt: Value(now),
      ));
    }
    await _db.replaceGroupMembers(groupId, members);

    // 群会话行：invite 时建会话并进列表；meta 只更新群名
    //（不能 upsert 缺省 updatedAt——必填列校验会失败，用定向 update）
    if (isInvite) {
      await _db.upsertConversation(ConversationsCompanion(
        id: Value(conversationIdOf(groupId)),
        displayName: Value(name),
        updatedAt: Value(now),
      ));
    } else {
      await _db.updateConversationDisplayName(conversationIdOf(groupId), name);
    }

    // 首次被拉入群：系统通知（meta 更新不打扰）
    if (isInvite && existing == null) {
      await _chatService.showGroupMessageNotification(
        groupName: name,
        senderName: await _resolveDisplayName(ownerDeviceId),
        content: trService('notifAddedToGroup'),
        conversationId: conversationIdOf(groupId),
      );
    }

    await _reloadGroup(groupId);

    // lastSeq 对账（仅 meta）：本地落后群主则补拉空洞。
    // invite 不做——邀请流程已有历史推送，避免重复流量。
    if (!isInvite) {
      final localMaxSeq = await _db.getGroupMaxSeq(groupId);
      if (lastSeq > localMaxSeq) {
        _log.i('_handleGroupStateFrame: lastSeq=$lastSeq > local=$localMaxSeq, syncing');
        try {
          await _chatService.sendGroupFrame(
            from,
            buildGroupSyncRequestFrame(groupId: groupId, afterSeq: localMaxSeq),
          );
        } catch (e) {
          _log.w('_handleGroupStateFrame: sync request failed: $e');
        }
      }
    }
    _emitGroups();
  }

  /// 收 groupKicked：清空成员表仅留自己 role='kicked'，
  /// UI 据此判断群只读（历史消息保留）
  Future<void> _handleGroupKicked(String from, Map<String, dynamic> event) async {
    final groupId = event['groupId'] as String?;
    if (groupId == null) return;
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != from) {
      _log.w('_handleGroupKicked: invalid frame from $from, drop');
      return;
    }
    _log.i('_handleGroupKicked: kicked from group $groupId');

    await _db.replaceGroupMembers(groupId, [
      GroupMembersCompanion(
        groupId: Value(groupId),
        deviceId: Value(_myDeviceId),
        role: const Value('kicked'),
        joinedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    ]);
    // 被踢系统通知（群会话保留只读，点击通知可查看历史）
    await _chatService.showGroupMessageNotification(
      groupName: group.name,
      senderName: '',
      content: trService('notifRemovedFromGroup'),
      conversationId: conversationIdOf(groupId),
    );
    await _reloadGroup(groupId);
    _emitGroups();
  }

  /// 收 groupLeave（仅群主）：removeGroupMember → epoch+1 → 推 groupMeta
  Future<void> _handleGroupLeave(String from, Map<String, dynamic> event) async {
    final groupId = event['groupId'] as String?;
    if (groupId == null) return;
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != _myDeviceId) {
      _log.w('_handleGroupLeave: not owner of $groupId, drop');
      return;
    }
    if (!await _db.isGroupMember(groupId, from)) {
      _log.w('_handleGroupLeave: $from is not a member, drop');
      return;
    }
    _log.i('_handleGroupLeave: $from leaves group $groupId');

    final leftName = await _resolveDisplayName(from);
    await _db.removeGroupMember(groupId, from);
    // 清掉退群者的扇出台账：不再向其补发，重试定时器也不再扫到
    await _db.deleteGroupFanoutForMember(groupId, from);
    await _db.incrementGroupEpoch(groupId);
    await _reloadGroup(groupId);

    // 退群系统消息
    await _ingestSystemMessage(
        groupId, encodeGroupSystemMessage('left', name: leftName));

    await _pushGroupMeta(groupId);
    _emitGroups();
  }

  // ---------------------------------------------------------------------------
  // 帧处理：消息流转
  // ---------------------------------------------------------------------------

  /// 收 groupMsg（仅群主）：校验发送者是成员 → 去重 → ingest
  Future<void> _handleGroupMsg(String from, Map<String, dynamic> event) async {
    final groupId = event['groupId'] as String?;
    final senderDeviceId = event['senderDeviceId'] as String?;
    final clientMsgId = event['clientMsgId'] as String?;
    final timestamp = _asInt(event['timestamp']);
    final text = event['text'] as String?;
    if (groupId == null ||
        senderDeviceId == null ||
        clientMsgId == null ||
        timestamp == null ||
        text == null) {
      _log.w('_handleGroupMsg: invalid frame from $from');
      return;
    }
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != _myDeviceId) {
      _log.w('_handleGroupMsg: not owner of $groupId, drop');
      return;
    }
    if (senderDeviceId != from) {
      _log.w('_handleGroupMsg: sender mismatch ($senderDeviceId != $from), drop');
      return;
    }
    // 黑名单发送者的上行消息直接丢弃：不落库、不通知、不转发（App Store 1.2）
    if (_chatService.isDeviceBlocked(senderDeviceId)) {
      _log.w('_handleGroupMsg: $senderDeviceId is blocked, drop');
      return;
    }
    // 被踢者/非成员的上行帧一律拒绝，并回发 groupKicked 告知——
    // 对方在我们这里不是成员却还在发消息，说明它离线期间被移出而未收到通知
    if (!await _db.isGroupMember(groupId, senderDeviceId)) {
      _log.w('_handleGroupMsg: $senderDeviceId is not a member, drop');
      try {
        await _chatService.sendGroupFrame(
          from,
          buildGroupKickedFrame(groupId: groupId),
        );
      } catch (e) {
        _log.d('_handleGroupMsg: kicked notify to $from failed: $e');
      }
      return;
    }

    final msgType = event['msgType'] as String? ?? 'text';
    // 不良内容过滤（App Store 1.2）：仅过滤收到的文本消息，系统事件不受影响
    var filteredText = text;
    if (msgType == 'text') {
      await ContentFilterService.instance.ensureLoaded();
      filteredText = ContentFilterService.instance.filterText(text);
    }
    // 文件名也是自报 UGC，统一过滤后再入库/扇出（App Store 1.2）
    final filteredFileName =
        await ContentFilterService.instance.filterTextAsync(event['fileName'] as String?);

    await _ingestGroupMessage(
      groupId: groupId,
      senderDeviceId: senderDeviceId,
      clientMsgId: clientMsgId,
      timestamp: timestamp,
      text: filteredText,
      replyToMessageId: event['replyToMessageId'] as String?,
      type: msgType,
      fileName: filteredFileName,
      fileSize: _asInt(event['fileSize']),
      audioDurationSeconds: _asInt(event['audioDurationSeconds']),
      folderFileCount: _asInt(event['folderFileCount']),
      mentions: (event['mentions'] as List?)?.cast<String>(),
      payload: event['payload'] as List<int>?,
    );
  }

  /// 群主侧消息入库与扇出：按 (senderDeviceId, clientMsgId) 去重
  ///（重发直接回已有 groupSeq 不再编号）→ 分配 groupSeq → 落库 →
  /// 其他成员写 fanout pending + 在线者立即扇出 → 发送者也收到 fanout
  ///（其送达确认 = 被群主接收并编号）。
  /// 媒体消息（type='image'/'file'）：[payload] 非空时把字节存到本机
  /// 群会话目录后落库带 filePath；[filePath] 为群主本地发送时的已有路径。
  Future<void> _ingestGroupMessage({
    required String groupId,
    required String senderDeviceId,
    required String clientMsgId,
    required int timestamp,
    required String text,
    String? replyToMessageId,
    String type = 'text',
    String? fileName,
    int? fileSize,
    int? audioDurationSeconds,
    int? folderFileCount,
    String? filePath,
    List<String>? mentions,
    List<int>? payload,
  }) async {
    final existing =
        await _db.getGroupMessageByClientMsgId(groupId, senderDeviceId, clientMsgId);
    if (existing != null && existing.groupSeq != null) {
      _log.i('_ingestGroupMessage: duplicate $clientMsgId, '
          're-fanout seq=${existing.groupSeq} to sender');
      await _fanoutGroupMessage(
        groupId: groupId,
        groupSeq: existing.groupSeq!,
        senderDeviceId: senderDeviceId,
        clientMsgId: clientMsgId,
        timestamp: existing.timestamp,
        text: existing.type == 'text' || existing.type == 'system'
            ? (existing.content ?? text)
            : (existing.fileName ?? text),
        replyToMessageId: existing.replyToMessageId,
        msgType: existing.type,
        fileName: existing.fileName,
        fileSize: existing.fileSize,
        folderFileCount: existing.type == 'folder'
            ? _folderCount(existing.content)
            : null,
        filePath: existing.filePath,
        mentions: existing.mentions != null
            ? (jsonDecode(existing.mentions!) as List).cast<String>()
            : null,
        onlySender: true,
      );
      return;
    }

    final seq = await _db.allocateGroupSeq(groupId);
    _log.i('_ingestGroupMessage: group=$groupId, clientMsgId=$clientMsgId, seq=$seq');

    // 媒体字节落盘（群主存储转发的"存储"）；群主本地发送时已有 filePath 直接用
    var localFilePath = filePath;
    if (payload != null && payload.isNotEmpty && fileName != null) {
      localFilePath = await _fileStorageService.saveReceivedFile(
        conversationIdOf(groupId),
        fileName,
        payload,
      );
    }
    final preview = _previewText(type, text, fileName);
    // 被@（含@所有人）时会话摘要带 [有人@我] 前缀
    final mentionsMe =
        await _shouldMarkMention(groupId, senderDeviceId, mentions);

    await _db.insertMessage(MessagesCompanion(
      id: Value(clientMsgId),
      conversationId: Value(conversationIdOf(groupId)),
      senderDeviceId: Value(senderDeviceId),
      isMe: Value(senderDeviceId == _myDeviceId),
      type: Value(type),
      content: Value(type == 'folder'
          ? jsonEncode({
              'c': folderFileCount ?? 0,
              if (fileSize != null && fileSize > 0) 't': fileSize,
            })
          : (type == 'text' || type == 'system' ? text : fileName ?? text)),
      fileName: Value(fileName),
      fileSize: Value(fileSize),
      audioDurationSeconds: Value(audioDurationSeconds),
      filePath: Value(localFilePath),
      replyToMessageId: Value(replyToMessageId),
      mentions: Value(
          mentions != null && mentions.isNotEmpty ? jsonEncode(mentions) : null),
      status: const Value('delivered'),
      groupSeq: Value(seq),
      timestamp: Value(timestamp),
    ));
    await _updateGroupConversationPreview(groupId, preview, timestamp,
        mentionsMe: mentionsMe);
    // 群主也是接收方：其他成员的上行消息同样计未读/通知（去重重发已在上方提前返回）
    await _countUnreadAndNotify(
      groupId: groupId,
      senderDeviceId: senderDeviceId,
      text: preview,
      mentionsMe: mentionsMe,
    );

    // 对每个其他成员写 fanout pending（发送者的送达确认走 fanout 帧，不建台账行）
    final members = _members[groupId] ?? await _db.getGroupMembers(groupId);
    final targets = members
        .where((m) => m.deviceId != senderDeviceId && m.role != 'kicked')
        .toList();
    await _db.insertGroupFanout([
      for (final m in targets)
        GroupFanoutCompanion(
          groupId: Value(groupId),
          groupSeq: Value(seq),
          memberDeviceId: Value(m.deviceId),
          status: const Value('pending'),
        ),
    ]);

    await _fanoutGroupMessage(
      groupId: groupId,
      groupSeq: seq,
      senderDeviceId: senderDeviceId,
      clientMsgId: clientMsgId,
      timestamp: timestamp,
      text: text,
      replyToMessageId: replyToMessageId,
      msgType: type,
      fileName: fileName,
      fileSize: fileSize,
      audioDurationSeconds: audioDurationSeconds,
      folderFileCount: folderFileCount,
      filePath: localFilePath,
      mentions: mentions,
      payload: payload,
    );
  }

  /// 群事件系统消息（建群/加入/移出/退群）：群主本地 ingest 并扇出，
  /// 走正常编号通道，成员端居中灰字展示，新成员补历史时也能拿到
  Future<void> _ingestSystemMessage(String groupId, String text) async {
    await _ingestGroupMessage(
      groupId: groupId,
      senderDeviceId: _myDeviceId,
      clientMsgId: const Uuid().v4(),
      timestamp: DateTime.now().millisecondsSinceEpoch,
      text: text,
      type: 'system',
    );
  }

  /// 群主扇出一条消息：目标是全体成员（含发送者本人，其送达确认），
  /// 排除自己和 kicked 标记行。[onlySender] 用于去重重发场景只回发送者。
  /// 发送成功的台账行置 sent，失败的留 pending 等重试定时器。
  /// 媒体消息带 [fileName]/[fileSize] 与 payload；[payload] 缺省时从
  /// [filePath] 读一次（群主本地发送 / 去重重发 / 历史推送场景）。
  Future<void> _fanoutGroupMessage({
    required String groupId,
    required int groupSeq,
    required String senderDeviceId,
    required String clientMsgId,
    required int timestamp,
    required String text,
    String? replyToMessageId,
    String? msgType,
    String? fileName,
    int? fileSize,
    int? audioDurationSeconds,
    int? folderFileCount,
    String? filePath,
    List<String>? mentions,
    List<int>? payload,
    bool onlySender = false,
  }) async {
    final members = _members[groupId] ?? const <GroupMember>[];
    final targetIds = <String>{
      if (!onlySender)
        for (final m in members)
          if (m.role != 'kicked') m.deviceId,
      senderDeviceId,
    }..remove(_myDeviceId);

    var effectivePayload = payload;
    if (effectivePayload == null && filePath != null) {
      try {
        effectivePayload = await File(filePath).readAsBytes();
      } catch (e) {
        _log.w('_fanoutGroupMessage: read media $filePath failed: $e');
      }
    }

    final frame = buildGroupMsgFanoutFrame(
      groupId: groupId,
      groupSeq: groupSeq,
      serverTimestamp: DateTime.now().millisecondsSinceEpoch,
      senderDeviceId: senderDeviceId,
      clientMsgId: clientMsgId,
      timestamp: timestamp,
      text: text,
      replyToMessageId: replyToMessageId,
      msgType: msgType,
      fileName: fileName,
      fileSize: fileSize,
      audioDurationSeconds: audioDurationSeconds,
      folderFileCount: folderFileCount,
      mentions: mentions,
      payload: effectivePayload,
    );

    for (final targetId in targetIds) {
      try {
        await _chatService.sendGroupFrame(targetId, frame);
        if (targetId != senderDeviceId) {
          await _db.updateGroupFanoutStatus(groupId, groupSeq, targetId, 'sent');
        }
      } catch (e) {
        // 离线成员挂 pending，由重试定时器/成员补拉兜底
        _log.d('_fanoutGroupMessage: to $targetId failed: $e');
      }
    }
  }

  /// 收 groupMsgFanout（成员路径）：按 clientMsgId 幂等落库
  ///（自己发的那条已存在则更新 groupSeq/status='delivered'）→
  /// 回 groupReceipt → 更新会话摘要；seq 跳号则发 groupSyncRequest 补拉
  Future<void> _handleGroupMsgFanout(
    String from,
    Map<String, dynamic> event,
  ) async {
    final groupId = event['groupId'] as String?;
    final groupSeq = _asInt(event['groupSeq']);
    final senderDeviceId = event['senderDeviceId'] as String?;
    final clientMsgId = event['clientMsgId'] as String?;
    final text = event['text'] as String?;
    if (groupId == null ||
        groupSeq == null ||
        senderDeviceId == null ||
        clientMsgId == null ||
        text == null) {
      _log.w('_handleGroupMsgFanout: invalid frame from $from');
      return;
    }
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != from) {
      _log.w('_handleGroupMsgFanout: not from owner, drop');
      return;
    }
    // 黑名单发送者的消息直接丢弃：不落库、不通知（App Store 1.2；自己的消息除外）
    if (senderDeviceId != _myDeviceId &&
        _chatService.isDeviceBlocked(senderDeviceId)) {
      _log.w('_handleGroupMsgFanout: $senderDeviceId is blocked, drop seq=$groupSeq');
      return;
    }
    // 本机已被移出该群：丢弃后续扇出（被踢时成员表被替换为只有自己
    // role='kicked' 的一行；查不到行说明是正常成员，不放行误判）
    final selfRow = await (_db.select(_db.groupMembers)
          ..where((m) =>
              m.groupId.equals(groupId) & m.deviceId.equals(_myDeviceId)))
        .getSingleOrNull();
    if (selfRow?.role == 'kicked') {
      _log.w('_handleGroupMsgFanout: kicked from $groupId, drop seq=$groupSeq');
      return;
    }
    // 显示用时间以群主侧 serverTimestamp 为准
    final serverTimestamp =
        _asInt(event['serverTimestamp']) ?? DateTime.now().millisecondsSinceEpoch;
    final msgType = event['msgType'] as String? ?? 'text';
    // 不良内容过滤（App Store 1.2）：仅过滤文本消息，系统事件不受影响
    if (msgType == 'text') {
      await ContentFilterService.instance.ensureLoaded();
    }
    final filteredText = msgType == 'text'
        ? ContentFilterService.instance.filterText(text)
        : text;
    // 文件名也是自报 UGC，统一过滤后再入库/落盘/预览（App Store 1.2）
    final fileName = await ContentFilterService.instance
        .filterTextAsync(event['fileName'] as String?);
    final fileSize = _asInt(event['fileSize']);
    final folderFileCount = _asInt(event['folderFileCount']);
    final audioDurationSeconds = _asInt(event['audioDurationSeconds']);
    final mentions = (event['mentions'] as List?)?.cast<String>();
    final payload = event['payload'] as List<int>?;

    // 跳号检查要在落库之前取本地 maxSeq
    final maxSeqBefore = await _db.getGroupMaxSeq(groupId);
    // 未读计数需要区分"新消息"与"重发/补拉过的重复扇出"
    final existingMsg = await _db.getMessageById(clientMsgId);
    final alreadyStored = existingMsg != null;

    // 媒体字节落盘。已有本地文件（自己发的那条 pending / 已扇出过的）不重复保存，
    // 避免 saveReceivedFile 重命名机制产生重复副本。
    String? filePath;
    if (payload != null &&
        payload.isNotEmpty &&
        existingMsg?.filePath == null) {
      filePath = await _fileStorageService.saveReceivedFile(
        conversationIdOf(groupId),
        fileName,
        payload,
      );
    }

    await _db.insertMessage(MessagesCompanion(
      id: Value(clientMsgId),
      conversationId: Value(conversationIdOf(groupId)),
      senderDeviceId: Value(senderDeviceId),
      isMe: Value(senderDeviceId == _myDeviceId),
      type: Value(msgType),
      content: Value(msgType == 'folder'
          ? jsonEncode({
              'c': folderFileCount ?? 0,
              if (fileSize != null && fileSize > 0) 't': fileSize,
            })
          : (msgType == 'text' || msgType == 'system' ? filteredText : fileName)),
      fileName: Value(fileName),
      fileSize: Value(fileSize),
      audioDurationSeconds: Value(audioDurationSeconds),
      // absent 保留已有 filePath（自己发的媒体消息本地已有文件）
      filePath: filePath != null ? Value(filePath) : const Value.absent(),
      replyToMessageId: Value(event['replyToMessageId'] as String?),
      mentions: Value(
          mentions != null && mentions.isNotEmpty ? jsonEncode(mentions) : null),
      status: const Value('delivered'),
      groupSeq: Value(groupSeq),
      timestamp: Value(serverTimestamp),
    ));
    _log.i('_handleGroupMsgFanout: group=$groupId, seq=$groupSeq, from=$senderDeviceId');

    // 送达回执（失败不致命：群主台账留 pending，重试会再来，幂等）
    try {
      await _chatService.sendGroupFrame(
        from,
        buildGroupReceiptFrame(groupId: groupId, groupSeq: groupSeq),
      );
    } catch (e) {
      _log.d('_handleGroupMsgFanout: receipt to owner failed: $e');
    }

    final preview = _previewText(msgType, filteredText, fileName);
    // 被@（含@所有人）时会话摘要带 [有人@我] 前缀并突破静音通知
    final mentionsMe =
        await _shouldMarkMention(groupId, senderDeviceId, mentions);
    await _updateGroupConversationPreview(groupId, preview, serverTimestamp,
        mentionsMe: mentionsMe);
    if (!alreadyStored) {
      await _countUnreadAndNotify(
        groupId: groupId,
        senderDeviceId: senderDeviceId,
        text: preview,
        mentionsMe: mentionsMe,
      );
    }

    // seq 跳号：向群主补拉 afterSeq=本地 maxSeq
    if (groupSeq > maxSeqBefore + 1) {
      _log.w('_handleGroupMsgFanout: seq gap $maxSeqBefore -> $groupSeq, syncing');
      try {
        await _chatService.sendGroupFrame(
          from,
          buildGroupSyncRequestFrame(groupId: groupId, afterSeq: maxSeqBefore),
        );
      } catch (e) {
        _log.w('_handleGroupMsgFanout: sync request failed: $e');
      }
    }
    _emitGroups();
  }

  /// 收 groupReceipt（仅群主）：对应台账行 delivered 后删除
  Future<void> _handleGroupReceipt(String from, Map<String, dynamic> event) async {
    final groupId = event['groupId'] as String?;
    final groupSeq = _asInt(event['groupSeq']);
    if (groupId == null || groupSeq == null) return;
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != _myDeviceId) return;

    await _db.deleteGroupFanout(groupId, groupSeq, from);
    _log.d('_handleGroupReceipt: group=$groupId, seq=$groupSeq, from=$from');
  }

  // ---------------------------------------------------------------------------
  // 帧处理：撤回
  // ---------------------------------------------------------------------------

  /// 收 groupRecall（仅群主，校验是消息作者）：
  /// 本地标 recalled → fanout groupRecallFanout 全员
  Future<void> _handleGroupRecall(String from, Map<String, dynamic> event) async {
    final groupId = event['groupId'] as String?;
    final clientMsgId = event['clientMsgId'] as String?;
    if (groupId == null || clientMsgId == null) return;
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != _myDeviceId) {
      _log.w('_handleGroupRecall: not owner of $groupId, drop');
      return;
    }
    // 校验作者是群主本人，按请求者身份查消息——查不到即非作者，拒绝
    final message =
        await _db.getGroupMessageByClientMsgId(groupId, from, clientMsgId);
    final seq = message?.groupSeq;
    if (message == null || seq == null) {
      _log.w('_handleGroupRecall: $from is not the author of $clientMsgId, drop');
      return;
    }
    _log.i('_handleGroupRecall: group=$groupId, seq=$seq, author=$from');

    await _db.updateMessageStatus(clientMsgId, 'recalled');

    final frame =
        buildGroupRecallFanoutFrame(groupId: groupId, groupSeq: seq);
    final members = _members[groupId] ?? const <GroupMember>[];
    for (final m in members) {
      if (m.deviceId == _myDeviceId || m.role == 'kicked') continue;
      try {
        await _chatService.sendGroupFrame(m.deviceId, frame);
      } catch (e) {
        _log.d('_handleGroupRecall: fanout to ${m.deviceId} failed: $e');
      }
    }
  }

  /// 收 groupRecallFanout：按 groupSeq 找消息标 recalled
  Future<void> _handleGroupRecallFanout(
    String from,
    Map<String, dynamic> event,
  ) async {
    final groupId = event['groupId'] as String?;
    final groupSeq = _asInt(event['groupSeq']);
    if (groupId == null || groupSeq == null) return;
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != from) {
      _log.w('_handleGroupRecallFanout: not from owner, drop');
      return;
    }

    final message = await _db.getGroupMessageBySeq(groupId, groupSeq);
    if (message == null) {
      _log.w('_handleGroupRecallFanout: no message for seq $groupSeq');
      return;
    }
    await _db.updateMessageStatus(message.id, 'recalled');
    _log.i('_handleGroupRecallFanout: group=$groupId, seq=$groupSeq recalled');
    _emitGroups();
  }

  // ---------------------------------------------------------------------------
  // 帧处理：补拉
  // ---------------------------------------------------------------------------

  /// 收 groupSyncRequest（仅群主）：回 groupSyncResponse（分页限量 200 条）
  Future<void> _handleGroupSyncRequest(
    String from,
    Map<String, dynamic> event,
  ) async {
    final groupId = event['groupId'] as String?;
    final afterSeq = _asInt(event['afterSeq']);
    if (groupId == null || afterSeq == null) return;
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != _myDeviceId) return;
    if (!await _db.isGroupMember(groupId, from)) {
      _log.w('_handleGroupSyncRequest: $from is not a member, drop');
      return;
    }
    _log.i('_handleGroupSyncRequest: group=$groupId, from=$from, afterSeq=$afterSeq');

    try {
      await _sendGroupHistory(from, groupId, afterSeq);
    } catch (e) {
      _log.w('_handleGroupSyncRequest: response to $from failed: $e');
    }
  }

  /// 推送一页群历史（200 条）：text/system 走 syncResponse（媒体消息只带
  /// 元数据壳——payload 塞不进 JSON 列表，但壳要留在列表里，否则成员端
  /// "满页续拉"的页数计数会漏掉媒体条数导致翻页中断）；媒体消息再逐条
  /// 用 groupMsgFanout 帧（从 filePath 读字节）补发，成员端按 clientMsgId
  /// 幂等落库并填上 filePath。
  Future<void> _sendGroupHistory(
    String targetDeviceId,
    String groupId,
    int afterSeq,
  ) async {
    final messages =
        await _db.getGroupMessagesAfterSeq(groupId, afterSeq, limit: 200);
    if (messages.isEmpty) return;

    await _chatService.sendGroupFrame(
      targetDeviceId,
      buildGroupSyncResponseFrame(
        groupId: groupId,
        messages: [for (final m in messages) _messageToFanoutMap(groupId, m)],
      ),
    );

    for (final m in messages) {
      if (m.type != 'image' && m.type != 'file' && m.type != 'audio') continue;
      final path = m.filePath;
      if (path == null) {
        _log.w('_sendGroupHistory: ${m.id} media has no filePath, skip');
        continue;
      }
      final List<int> bytes;
      try {
        bytes = await File(path).readAsBytes();
      } catch (e) {
        _log.w('_sendGroupHistory: read $path failed, skip: $e');
        continue;
      }
      await _chatService.sendGroupFrame(
        targetDeviceId,
        buildGroupMsgFanoutFrame(
          groupId: groupId,
          groupSeq: m.groupSeq!,
          serverTimestamp: m.timestamp,
          senderDeviceId: m.senderDeviceId,
          clientMsgId: m.id,
          timestamp: m.timestamp,
          text: m.content ?? m.fileName ?? '',
          replyToMessageId: m.replyToMessageId,
          msgType: m.type,
          fileName: m.fileName,
          fileSize: m.fileSize,
          audioDurationSeconds: m.audioDurationSeconds,
          payload: bytes,
        ),
      );
    }
  }

  /// 收 groupSyncResponse：逐条按 fanout 逻辑幂等落库
  Future<void> _handleGroupSyncResponse(
    String from,
    Map<String, dynamic> event,
  ) async {
    final groupId = event['groupId'] as String?;
    final messagesRaw = event['messages'] as List<dynamic>?;
    if (groupId == null || messagesRaw == null) return;
    final group = _groups[groupId];
    if (group == null || group.ownerDeviceId != from) {
      _log.w('_handleGroupSyncResponse: not from owner, drop');
      return;
    }
    _log.i('_handleGroupSyncResponse: group=$groupId, ${messagesRaw.length} messages');

    // 不良内容过滤（App Store 1.2）：词表加载一次，循环内只对文本消息生效
    await ContentFilterService.instance.ensureLoaded();
    // 本批最大 groupSeq：整页都是黑名单消息时本地 maxSeq 不会前进，
    // 继续翻页要以后者为准防死循环
    var batchMaxSeq = 0;
    String? lastText;
    int lastTimestamp = 0;
    // 本批补拉中"真正新到本机"的他人消息（未读计数与一次通知用）
    var newMessageCount = 0;
    String? lastNewSenderDeviceId;
    String? lastNewText;
    var anyMentionMe = false;
    for (final raw in messagesRaw) {
      if (raw is! Map) continue;
      final map = raw.cast<String, dynamic>();
      final groupSeq = _asInt(map['groupSeq']);
      final senderDeviceId = map['senderDeviceId'] as String?;
      final clientMsgId = map['clientMsgId'] as String?;
      final text = map['text'] as String?;
      if (groupSeq == null ||
          senderDeviceId == null ||
          clientMsgId == null ||
          text == null) {
        continue;
      }
      if (groupSeq > batchMaxSeq) batchMaxSeq = groupSeq;
      // 黑名单发送者的消息直接丢弃：不落库、不计未读、不通知（自己的消息除外）
      if (senderDeviceId != _myDeviceId &&
          _chatService.isDeviceBlocked(senderDeviceId)) {
        continue;
      }
      final serverTimestamp = _asInt(map['serverTimestamp']) ??
          _asInt(map['timestamp']) ??
          DateTime.now().millisecondsSinceEpoch;
      final alreadyStored = await _db.getMessageById(clientMsgId) != null;
      final msgType = map['msgType'] as String? ?? 'text';
      // 仅过滤文本消息，系统事件不受影响
      final filteredText = msgType == 'text'
          ? ContentFilterService.instance.filterText(text)
          : text;
      // 文件名也是自报 UGC，补拉的历史同样过滤后再入库（App Store 1.2）
      final fileName = await ContentFilterService.instance
          .filterTextAsync(map['fileName'] as String?);
      final mentions = (map['mentions'] as List?)?.cast<String>();
      await _db.insertMessage(MessagesCompanion(
        id: Value(clientMsgId),
        conversationId: Value(conversationIdOf(groupId)),
        senderDeviceId: Value(senderDeviceId),
        isMe: Value(senderDeviceId == _myDeviceId),
        type: Value(msgType),
        content: Value(
            msgType == 'text' || msgType == 'system' ? filteredText : fileName),
        fileName: Value(fileName),
        fileSize: Value(_asInt(map['fileSize'])),
        audioDurationSeconds: Value(_asInt(map['audioDurationSeconds'])),
        replyToMessageId: Value(map['replyToMessageId'] as String?),
        mentions: Value(
            mentions != null && mentions.isNotEmpty ? jsonEncode(mentions) : null),
        status: const Value('delivered'),
        groupSeq: Value(groupSeq),
        timestamp: Value(serverTimestamp),
      ));
      final itemPreview = _previewText(msgType, filteredText, fileName);
      if (!alreadyStored && senderDeviceId != _myDeviceId) {
        newMessageCount++;
        lastNewSenderDeviceId = senderDeviceId;
        lastNewText = itemPreview;
        // 补拉批次里任意一条新消息@了我，摘要前缀与通知都按被@处理
        if (await _shouldMarkMention(
          groupId,
          senderDeviceId,
          mentions,
        )) {
          anyMentionMe = true;
        }
      }
      lastText = itemPreview;
      lastTimestamp = serverTimestamp;
    }
    if (lastText != null) {
      await _updateGroupConversationPreview(groupId, lastText, lastTimestamp,
          mentionsMe: anyMentionMe);
    }
    if (newMessageCount > 0 && lastNewText != null) {
      await _countUnreadAndNotify(
        groupId: groupId,
        senderDeviceId: lastNewSenderDeviceId!,
        text: lastNewText,
        unreadDelta: newMessageCount,
        mentionsMe: anyMentionMe,
      );
    }

    // 满页（200 条）说明群主侧可能还有更多，以新的本地 maxSeq 继续翻页补拉
    if (messagesRaw.length >= 200) {
      final maxSeq = await _db.getGroupMaxSeq(groupId);
      // 黑名单消息不落库，afterSeq 取本地 maxSeq 与本批最大 groupSeq 的较大者
      final afterSeq = batchMaxSeq > maxSeq ? batchMaxSeq : maxSeq;
      _log.i('_handleGroupSyncResponse: full page, continue sync afterSeq=$afterSeq');
      try {
        await _chatService.sendGroupFrame(
          from,
          buildGroupSyncRequestFrame(groupId: groupId, afterSeq: afterSeq),
        );
      } catch (e) {
        _log.w('_handleGroupSyncResponse: continue sync failed: $e');
      }
    }
    _emitGroups();
  }

  // ---------------------------------------------------------------------------
  // 扇出重试（群主侧）
  // ---------------------------------------------------------------------------

  /// 10s 周期维护：群主侧扇出重试 + 'sent' 超时降级 + 成员侧上行确认超时扫描。
  Future<void> _periodicMaintenance() async {
    await _retryPendingFanout();
    await _downgradeStaleSentFanout();
    await _sweepStaleUplinks();
  }

  /// 'sent' 超时降级：扇出写半开连接假成功置 sent 后不再被重试扫描，
  /// 超过 [_fanoutSentTimeout] 未收到送达回执降回 pending，由现有重试
  /// 逻辑重发。成员端按 clientMsgId 幂等，重复收到无害。
  Future<void> _downgradeStaleSentFanout() async {
    final stale =
        await _db.getStaleSentGroupFanout(_fanoutSentTimeout.inMilliseconds);
    for (final row in stale) {
      _log.w('_downgradeStaleSentFanout: ${row.groupId}#${row.groupSeq} '
          '-> ${row.memberDeviceId} 回执超时，降回 pending');
      await _db.downgradeGroupFanoutToPending(
          row.groupId, row.groupSeq, row.memberDeviceId);
    }
  }

  /// 成员侧上行确认超时扫描：本机发出的群消息超过
  /// [_uplinkConfirmTimeout] 仍是 pending，说明群主实际没收到
  /// （典型场景：群主刚掉线但在线状态还没更新，帧写进了半开连接），
  /// 置 failed 让 UI 显示"失败"，用户可手动重发。
  Future<void> _sweepStaleUplinks() async {
    final stale = await _db.getStalePendingGroupUplinks(
      _uplinkConfirmTimeout.inMilliseconds,
    );
    for (final message in stale) {
      _log.w('_sweepStaleUplinks: ${message.id} 确认超时，置 failed');
      await _db.updateMessageStatus(message.id, 'failed');
    }
  }

  /// 10s 定时扫 pending 扇出台账：目标在线则重发 groupMsgFanout 并置 sent。
  /// 每行独立 try/catch，单行失败不影响其他行。
  /// 每轮结束时执行台账条数上限（设计文档"每个成员最多保留最近 500 条"）。
  Future<void> _retryPendingFanout() async {
    final pending = await _db.getPendingGroupFanout();
    if (pending.isEmpty) return;

    final fanoutPairs = <(String, String)>{};
    for (final row in pending) {
      fanoutPairs.add((row.groupId, row.memberDeviceId));
      try {
        // 只处理自己作为群主的群
        final group = _groups[row.groupId];
        if (group == null || group.ownerDeviceId != _myDeviceId) continue;
        // 目标已不在群里（被踢/退群竞态残留的台账行）：删除并跳过，
        // 被踢者不应再收到群消息
        if (!await _db.isGroupMember(row.groupId, row.memberDeviceId)) {
          _log.w('_retryPendingFanout: ${row.memberDeviceId} not a member of '
              '${row.groupId}, drop fanout row');
          await _db.deleteGroupFanout(
              row.groupId, row.groupSeq, row.memberDeviceId);
          continue;
        }
        if (_chatService.getOnlineDevice(row.memberDeviceId) == null) continue;

        final message =
            await _db.getGroupMessageBySeq(row.groupId, row.groupSeq);
        final text = message == null
            ? null
            : (message.type == 'text' || message.type == 'system'
                ? message.content
                : (message.fileName ?? message.content));
        if (message == null || text == null) {
          // 消息已不存在（如被删），台账行没有存在意义
          await _db.deleteGroupFanout(
              row.groupId, row.groupSeq, row.memberDeviceId);
          continue;
        }

        // 媒体消息重发要从本地文件重建 payload；文件读不到跳过该行
        final isMedia = message.type == 'image' ||
            message.type == 'file' ||
            message.type == 'audio' ||
            message.type == 'folder';
        List<int>? payload;
        if (isMedia) {
          final path = message.filePath;
          if (path == null) {
            _log.w('_retryPendingFanout: ${row.groupId}#${row.groupSeq} '
                'media has no filePath, skip');
            continue;
          }
          try {
            payload = await File(path).readAsBytes();
          } catch (e) {
            _log.w('_retryPendingFanout: read $path failed, skip: $e');
            continue;
          }
        }

        await _chatService.sendGroupFrame(
          row.memberDeviceId,
          buildGroupMsgFanoutFrame(
            groupId: row.groupId,
            groupSeq: row.groupSeq,
            serverTimestamp: DateTime.now().millisecondsSinceEpoch,
            senderDeviceId: message.senderDeviceId,
            clientMsgId: message.id,
            timestamp: message.timestamp,
            text: text,
            replyToMessageId: message.replyToMessageId,
            msgType: message.type,
            fileName: message.fileName,
            fileSize: message.fileSize,
            audioDurationSeconds: message.audioDurationSeconds,
            folderFileCount:
                message.type == 'folder' ? _folderCount(message.content) : null,
            payload: payload,
          ),
        );
        await _db.updateGroupFanoutStatus(
            row.groupId, row.groupSeq, row.memberDeviceId, 'sent');
        _log.i('_retryPendingFanout: resent ${row.groupId}#${row.groupSeq} '
            '-> ${row.memberDeviceId}');
      } catch (e) {
        _log.w('_retryPendingFanout: ${row.groupId}#${row.groupSeq} '
            '-> ${row.memberDeviceId} failed: $e');
      }
    }

    // 台账上限：每个成员只保留 groupSeq 最新的 500 条，超出删除。
    // 被丢弃的扇出项由成员重新上线后的 groupSyncRequest 补拉兜底。
    for (final (groupId, memberDeviceId) in fanoutPairs) {
      try {
        await _db.deleteStaleGroupFanout(
            groupId, memberDeviceId, _maxFanoutPerMember);
      } catch (e) {
        _log.w('_retryPendingFanout: trim $groupId/$memberDeviceId failed: $e');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 工具
  // ---------------------------------------------------------------------------

  /// 推 groupMeta 全量状态给全体成员（[exclude] 中的成员除外，如刚被踢者）
  Future<void> _pushGroupMeta(
    String groupId, {
    Set<String> exclude = const {},
  }) async {
    final group = _groups[groupId];
    final members = _members[groupId];
    if (group == null || members == null) return;

    final groupMap = _groupToMap(group);
    final memberMaps = _membersToMaps(members);
    for (final m in members) {
      if (m.deviceId == _myDeviceId ||
          m.role == 'kicked' ||
          exclude.contains(m.deviceId)) {
        continue;
      }
      try {
        await _chatService.sendGroupFrame(
          m.deviceId,
          buildGroupMetaFrame(
            group: groupMap,
            members: memberMaps,
            epoch: group.epoch,
            lastSeq: group.lastSeq,
          ),
        );
      } catch (e) {
        // 离线成员收不到 meta，重连后由下一次变更或补拉兜底
        _log.d('_pushGroupMeta: to ${m.deviceId} failed: $e');
      }
    }
  }

  /// 变更后从 DB 重载群缓存
  Future<void> _reloadGroup(String groupId) async {
    final group = await _db.getGroup(groupId);
    if (group == null) return;
    _groups[groupId] = group;
    _members[groupId] = await _db.getGroupMembers(groupId);
  }

  /// 更新群会话摘要（displayName=群名）。
  /// ChatService 的 _updateConversationPreview 是私有的且按设备解析昵称，
  /// 群会话直接在这里操作 db。
  Future<void> _updateGroupConversationPreview(
    String groupId,
    String preview,
    int timestamp, {
    bool mentionsMe = false,
  }) async {
    final groupName =
        _groups[groupId]?.name ?? (await _db.getGroup(groupId))?.name ?? trService('group');
    await _db.upsertConversation(ConversationsCompanion(
      id: Value(conversationIdOf(groupId)),
      displayName: Value(groupName),
      // 被@时摘要带红色 [有人@我] 前缀（UI 按前缀识别着色），已读时剥离
      lastMessagePreview:
          Value(mentionsMe ? '$kMentionedMePrefix$preview' : preview),
      updatedAt: Value(timestamp),
    ));
  }

  /// 是否需要给本条消息打"有人@我"标记：被@（含@所有人）、非自己发的、
  /// 且群会话不在前台——正在查看该群时用户直接看到消息，
  /// 未读与@标记都不产生（与 [_countUnreadAndNotify] 的前台抑制一致）
  Future<bool> _shouldMarkMention(
    String groupId,
    String senderDeviceId,
    List<String>? mentions,
  ) async {
    if (senderDeviceId == _myDeviceId || mentions == null) return false;
    if (!mentions.contains(_myDeviceId) && !mentions.contains('all')) {
      return false;
    }
    return !await _chatService.isConversationActive(conversationIdOf(groupId));
  }

  /// 群消息未读计数 + 系统通知：仅他人消息、群会话不在前台时生效；
  /// 免打扰检查在 ChatService.showGroupMessageNotification 内完成。
  /// 撤回不走这里，不产生未读/通知。
  /// [mentionsMe] 为 true 时被@的通知突破免打扰，正文带 [有人@我] 前缀。
  Future<void> _countUnreadAndNotify({
    required String groupId,
    required String senderDeviceId,
    required String text,
    int unreadDelta = 1,
    bool mentionsMe = false,
  }) async {
    if (senderDeviceId == _myDeviceId) return;
    final conversationId = conversationIdOf(groupId);
    if (await _chatService.isConversationActive(conversationId)) return;

    for (var i = 0; i < unreadDelta; i++) {
      await _db.incrementUnreadCount(conversationId);
    }

    final groupName =
        _groups[groupId]?.name ?? (await _db.getGroup(groupId))?.name ?? trService('group');
    final senderName = await _resolveDisplayName(senderDeviceId);
    await _chatService.showGroupMessageNotification(
      groupName: groupName,
      senderName: senderName,
      content: text,
      conversationId: conversationId,
      mentionsMe: mentionsMe,
    );
  }

  /// 成员昵称实时解析：在线设备优先，已知设备兜底（成员表不存昵称快照）。
  /// 昵称是自报 UGC，返回前统一过一遍不良内容过滤（App Store 1.2）——
  /// 系统消息、群通知标题、文件接收确认里的成员名都不会泄漏脏话。
  Future<String> _resolveDisplayName(String deviceId) async {
    final online = _chatService.getOnlineDevice(deviceId);
    if (online != null && online.displayName.isNotEmpty) {
      return ContentFilterService.instance.filterTextAsync(online.displayName);
    }
    final known = await _db.getKnownDevice(deviceId);
    if (known != null && known.displayName.isNotEmpty) {
      return ContentFilterService.instance.filterTextAsync(known.displayName);
    }
    return trService('user');
  }

  Map<String, dynamic> _groupToMap(Group group) => {
        'groupId': group.groupId,
        'name': group.name,
        'ownerDeviceId': group.ownerDeviceId,
        'epoch': group.epoch,
        'lastSeq': group.lastSeq,
      };

  List<Map<String, dynamic>> _membersToMaps(List<GroupMember> members) => [
        for (final m in members)
          {
            'deviceId': m.deviceId,
            'role': m.role,
            'joinedAt': m.joinedAt,
          },
      ];

  /// 消息行编码为扇出帧同款 metadata map（groupSyncResponse 的元素）。
  /// messages 表不存 serverTimestamp，补拉时用落库的 timestamp 代替。
  /// 媒体消息只带元数据（无 payload），payload 由单独的扇出帧补发。
  Map<String, dynamic> _messageToFanoutMap(String groupId, Message m) => {
        'groupId': groupId,
        'groupSeq': m.groupSeq,
        'serverTimestamp': m.timestamp,
        'senderDeviceId': m.senderDeviceId,
        'clientMsgId': m.id,
        'timestamp': m.timestamp,
        'msgType': m.type,
        if (m.content != null) 'text': m.content,
        if (m.replyToMessageId != null) 'replyToMessageId': m.replyToMessageId,
        if (m.fileName != null) 'fileName': m.fileName,
        if (m.fileSize != null) 'fileSize': m.fileSize,
        if (m.audioDurationSeconds != null)
          'audioDurationSeconds': m.audioDurationSeconds,
        if (m.mentions != null)
          'mentions': (jsonDecode(m.mentions!) as List).cast<String>(),
      };

  int? _asInt(Object? value) =>
      value is int ? value : (value is num ? value.toInt() : null);

  void _emitGroups() {
    if (_groupsController.isClosed) return;
    final list = _groups.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _groupsController.add(List.unmodifiable(list));
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _groupEventSubscription?.cancel();
    await _onlineDevicesSubscription?.cancel();
    _fanoutRetryTimer?.cancel();
    await _groupsController.close();
  }
}
