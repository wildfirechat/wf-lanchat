import 'dart:convert';
import 'dart:typed_data';

/// 消息类型
enum MessageType {
  heartbeat(0x01),
  // 0x02 旧 handshake 已废弃（设备全部重部署，不兼容旧端）
  authHello(0x03),
  authHelloAck(0x04),
  authFinish(0x05),
  text(0x10),
  image(0x11),
  audio(0x12),
  file(0x13),
  /// 文件夹消息：payload 为打包后的 zip；metadata 带 fileName/fileSize/
  /// folderFileCount（文件数），fileSize 是解压后的总大小
  folder(0x14),
  fileMeta(0x20),
  fileChunk(0x21),
  fileAck(0x22),
  deliveryReceipt(0x30),
  recall(0x40),
  callSignal(0x50),
  callLog(0x51),
  typing(0x60),
  avatarRequest(0x61),
  avatarData(0x62),
  // 群聊（群主中心制）
  groupInvite(0x70),
  groupMeta(0x71),
  groupKicked(0x72),
  groupLeave(0x73),
  groupMsg(0x74),
  groupMsgFanout(0x75),
  groupReceipt(0x76),
  groupRecall(0x77),
  groupRecallFanout(0x78),
  groupSyncRequest(0x79),
  groupSyncResponse(0x7A);

  final int value;
  const MessageType(this.value);

  static MessageType fromValue(int value) {
    return MessageType.values.firstWhere(
      (e) => e.value == value,
      orElse: () => throw ArgumentError('Unknown message type: $value'),
    );
  }
}

/// 协议帧
class ProtocolFrame {
  final MessageType type;
  final Map<String, dynamic> metadata;
  final List<int> payload;

  ProtocolFrame({
    required this.type,
    required this.metadata,
    this.payload = const [],
  });

  @override
  String toString() {
    return 'ProtocolFrame(type: ${type.name}, metadata: $metadata, payload: ${payload.length} bytes)';
  }
}

/// 帧解码器，处理 TCP 粘包
///
/// 采用「可增长缓冲 + 读游标」：已消费的数据不再搬运，每帧只拷贝自己的
/// payload。旧实现每个 decode 都 `toBytes()` 整段拷贝再把剩余数据 sublist
/// 成新缓冲，解析 N 个分片帧就是 O(n²) 拷贝（50MB 文件接近 20GB 内存搬运）。
class FrameDecoder {
  static const int _minFrameLength = 9; // 4 总长度 + 1 类型 + 4 元数据长度
  static const int _maxFrameLength = 50 * 1024 * 1024;

  /// 空闲时保留的缓冲上限，避免 50MB 大帧传完后长期占着内存
  static const int _idleBufferSize = 64 * 1024;

  Uint8List _buffer = Uint8List(8 * 1024);

  /// 第一个未消费字节
  int _start = 0;

  /// 有效数据末尾（不含）
  int _end = 0;

  int get _available => _end - _start;

  void add(List<int> data) {
    if (data.isEmpty) return;
    _makeRoom(data.length);
    _buffer.setRange(_end, _end + data.length, data);
    _end += data.length;
  }

  /// 保证 [_end] 之后还能写 [extra] 字节：先复用已消费的前缀，不够再扩容
  void _makeRoom(int extra) {
    if (_end + extra <= _buffer.length) return;

    if (_start > 0) {
      final live = _available;
      _buffer.setRange(0, live, _buffer, _start);
      _start = 0;
      _end = live;
      if (_end + extra <= _buffer.length) return;
    }

    var capacity = _buffer.length;
    while (capacity < _end + extra) {
      capacity *= 2;
    }
    final next = Uint8List(capacity);
    next.setRange(0, _end, _buffer);
    _buffer = next;
  }

  /// 尝试从缓冲区解析出一帧，如果数据不足返回 null
  ProtocolFrame? decode() {
    if (_available < _minFrameLength) return null;

    final totalLength = _readUint32(_buffer, _start);
    if (totalLength < _minFrameLength || totalLength > _maxFrameLength) {
      // 帧头不可信，无法重新同步，清空缓冲区
      _reset();
      return null;
    }
    if (_available < totalLength) return null;

    final typeValue = _buffer[_start + 4];
    final metadataLength = _readUint32(_buffer, _start + 5);
    final frameEnd = _start + totalLength;
    if (_minFrameLength + metadataLength > totalLength) {
      // totalLength 本身可信，按它跳过这一帧即可，不必丢掉后面已缓冲的
      // 合法帧（旧实现清空整个缓冲，会连带丢掉同批到达的后续帧）
      _advance(frameEnd);
      return null;
    }

    final metadataStart = _start + _minFrameLength;
    final payloadStart = metadataStart + metadataLength;

    final MessageType type;
    final Map<String, dynamic> metadata;
    try {
      // 元数据只在本帧解析期间使用，直接按视图解码，不额外拷贝
      type = MessageType.fromValue(typeValue);
      metadata = jsonDecode(
        utf8.decode(Uint8List.sublistView(_buffer, metadataStart, payloadStart)),
      ) as Map<String, dynamic>;
    } catch (e) {
      // 类型/JSON 解析失败，丢弃该帧
      _advance(frameEnd);
      return null;
    }

    // payload 必须是独立副本：缓冲区随后会被复用/扩容，视图会失效
    final payload = _buffer.sublist(payloadStart, frameEnd);
    _advance(frameEnd);
    return ProtocolFrame(type: type, metadata: metadata, payload: payload);
  }

  void _advance(int frameEnd) {
    _start = frameEnd;
    if (_start == _end) {
      _start = 0;
      _end = 0;
      // 大帧传完后回收缓冲，避免按历史最大帧长期占用内存
      if (_buffer.length > _idleBufferSize * 16) {
        _buffer = Uint8List(_idleBufferSize);
      }
    }
  }

  void _reset() {
    _start = 0;
    _end = 0;
  }

  static int _readUint32(List<int> bytes, int offset) {
    return (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
  }
}

/// 帧编码
List<int> encodeFrame(ProtocolFrame frame) {
  final metadataBytes = utf8.encode(jsonEncode(frame.metadata));
  final payload = frame.payload;
  final totalLength = 4 + 1 + 4 + metadataBytes.length + payload.length;

  final buffer = BytesBuilder();
  _writeUint32(buffer, totalLength);
  buffer.addByte(frame.type.value);
  _writeUint32(buffer, metadataBytes.length);
  buffer.add(metadataBytes);
  buffer.add(payload);
  return buffer.toBytes();
}

void _writeUint32(BytesBuilder buffer, int value) {
  buffer.addByte((value >> 24) & 0xFF);
  buffer.addByte((value >> 16) & 0xFF);
  buffer.addByte((value >> 8) & 0xFF);
  buffer.addByte(value & 0xFF);
}

/// 构建媒体/文件消息帧
/// [type] 必须是 image / audio / file
/// [audioDurationSeconds] 仅语音消息携带，供接收方展示时长
ProtocolFrame buildMediaFrame({
  required MessageType type,
  required String messageId,
  required String senderDeviceId,
  required int timestamp,
  required String fileName,
  required int fileSize,
  String? mimeType,
  String? replyToMessageId,
  int? audioDurationSeconds,
  int? folderFileCount,
  required List<int> fileBytes,
}) {
  return ProtocolFrame(
    type: type,
    metadata: {
      'messageId': messageId,
      'senderDeviceId': senderDeviceId,
      'timestamp': timestamp,
      'fileName': fileName,
      'fileSize': fileSize,
      if (mimeType != null) 'mimeType': mimeType,
      if (replyToMessageId != null) 'replyToMessageId': replyToMessageId,
      if (audioDurationSeconds != null)
        'audioDurationSeconds': audioDurationSeconds,
      if (folderFileCount != null) 'folderFileCount': folderFileCount,
    },
    payload: fileBytes,
  );
}

/// 构建文件夹清单帧：一条 folder 消息，payload 为空；后续每个文件用
/// `transferId` 走 fileMeta/fileChunk 逐文件流式发送，不压缩、不打包。
ProtocolFrame buildFolderManifestFrame({
  required String messageId,
  required String senderDeviceId,
  required int timestamp,
  required String folderName,
  required int fileSize,
  required int folderFileCount,
  required List<Map<String, dynamic>> files,
  String? replyToMessageId,
}) {
  return ProtocolFrame(
    type: MessageType.folder,
    metadata: {
      'messageId': messageId,
      'senderDeviceId': senderDeviceId,
      'timestamp': timestamp,
      // fileName 供旧接收端兼容，folderName 是流式文件夹消息的标准字段
      'fileName': folderName,
      'folderName': folderName,
      'fileSize': fileSize,
      'folderFileCount': folderFileCount,
      'folderFiles': files,
      if (replyToMessageId != null) 'replyToMessageId': replyToMessageId,
    },
  );
}

/// 构建文件元数据帧（大文件分片传输起始帧）
/// [mediaType] 为原始媒体类型，用于接收方区分 image/audio/file
ProtocolFrame buildFileMetaFrame({
  required String messageId,
  required String senderDeviceId,
  required int timestamp,
  required String fileName,
  required int fileSize,
  required int chunkSize,
  required int totalChunks,
  MessageType mediaType = MessageType.file,
  String? replyToMessageId,
  int? audioDurationSeconds,
  int? folderFileCount,
  String? transferId,
  String? folderMessageId,
  String? folderName,
  String? folderPath,
  int? folderIndex,
}) {
  return ProtocolFrame(
    type: MessageType.fileMeta,
    metadata: {
      'messageId': messageId,
      'senderDeviceId': senderDeviceId,
      'timestamp': timestamp,
      'fileName': fileName,
      'fileSize': fileSize,
      'chunkSize': chunkSize,
      'totalChunks': totalChunks,
      'mediaType': mediaType.value,
      if (replyToMessageId != null) 'replyToMessageId': replyToMessageId,
      if (audioDurationSeconds != null)
        'audioDurationSeconds': audioDurationSeconds,
      if (folderFileCount != null) 'folderFileCount': folderFileCount,
      if (transferId != null) 'transferId': transferId,
      if (folderMessageId != null) 'folderMessageId': folderMessageId,
      if (folderName != null) 'folderName': folderName,
      if (folderPath != null) 'folderPath': folderPath,
      if (folderIndex != null) 'folderIndex': folderIndex,
    },
  );
}

/// 构建文件接收确认帧。
/// [accepted] 为 false 表示接收方拒收（接收前确认场景），缺省/true 为接受。
ProtocolFrame buildFileAckFrame({required String messageId, bool accepted = true}) {
  return ProtocolFrame(
    type: MessageType.fileAck,
    metadata: {
      'messageId': messageId,
      if (!accepted) 'accepted': false,
    },
  );
}

/// 构建文件分片帧
ProtocolFrame buildFileChunkFrame({
  required String messageId,
  required int chunkIndex,
  required List<int> chunkBytes,
  String? transferId,
}) {
  return ProtocolFrame(
    type: MessageType.fileChunk,
    metadata: {
      'messageId': messageId,
      'chunkIndex': chunkIndex,
      if (transferId != null) 'transferId': transferId,
    },
    payload: chunkBytes,
  );
}

/// 构建文本消息帧
ProtocolFrame buildTextFrame({
  required String messageId,
  required String senderDeviceId,
  required int timestamp,
  required String text,
  String? replyToMessageId,
}) {
  return ProtocolFrame(
    type: MessageType.text,
    metadata: {
      'messageId': messageId,
      'senderDeviceId': senderDeviceId,
      'timestamp': timestamp,
      'text': text,
      if (replyToMessageId != null) 'replyToMessageId': replyToMessageId,
    },
  );
}

/// 构建认证握手帧（TCP 发起方）：公钥 + 随机数
ProtocolFrame buildAuthHelloFrame({
  required String deviceId,
  required String displayName,
  required String publicKey, // base64
  required String nonce, // base64
  int caps = 0,
}) {
  return ProtocolFrame(
    type: MessageType.authHello,
    metadata: {
      'deviceId': deviceId,
      'displayName': displayName,
      'publicKey': publicKey,
      'nonce': nonce,
      'caps': caps,
    },
  );
}

/// 构建认证握手应答帧（接收方）：公钥 + 随机数 + transcript 签名
ProtocolFrame buildAuthHelloAckFrame({
  required String deviceId,
  required String displayName,
  required String publicKey, // base64
  required String nonce, // base64
  required String signature, // base64
  int caps = 0,
}) {
  return ProtocolFrame(
    type: MessageType.authHelloAck,
    metadata: {
      'deviceId': deviceId,
      'displayName': displayName,
      'publicKey': publicKey,
      'nonce': nonce,
      'signature': signature,
      'caps': caps,
    },
  );
}

/// 构建认证完成帧（发起方）：transcript 签名
ProtocolFrame buildAuthFinishFrame({required String signature}) {
  return ProtocolFrame(
    type: MessageType.authFinish,
    metadata: {'signature': signature},
  );
}

/// 构建心跳帧
ProtocolFrame buildHeartbeatFrame() {
  return ProtocolFrame(
    type: MessageType.heartbeat,
    metadata: {'ts': DateTime.now().millisecondsSinceEpoch},
  );
}

/// 构建送达回执帧
ProtocolFrame buildDeliveryReceiptFrame({required String messageId}) {
  return ProtocolFrame(
    type: MessageType.deliveryReceipt,
    metadata: {'messageId': messageId},
  );
}

/// 构建撤回消息帧
ProtocolFrame buildRecallFrame({
  required String messageId,
  required String senderDeviceId,
  required int timestamp,
}) {
  return ProtocolFrame(
    type: MessageType.recall,
    metadata: {
      'messageId': messageId,
      'senderDeviceId': senderDeviceId,
      'timestamp': timestamp,
    },
  );
}

/// 构建音视频通话信令帧
///
/// [signalType]：invite / accept / bye / signal。
/// - invite：带 [audioOnly]
/// - bye：带 [reason]（hangup / reject / busy / timeout / error）
/// - signal：[data] 为 WebRTC 信令 `{type: offer|answer, sdp}` 或
///   `{type: candidate, label, id, candidate}`
ProtocolFrame buildCallSignalFrame({
  required String callId,
  required String senderDeviceId,
  required String signalType,
  bool? audioOnly,
  String? reason,
  Map<String, dynamic>? data,
}) {
  return ProtocolFrame(
    type: MessageType.callSignal,
    metadata: {
      'callId': callId,
      'senderDeviceId': senderDeviceId,
      'signalType': signalType,
      if (audioOnly != null) 'audioOnly': audioOnly,
      if (reason != null) 'reason': reason,
      if (data != null) 'data': data,
    },
  );
}

/// 构建"正在输入"瞬态事件帧（不落库、不回执；接收端 6s 无后续自动消失，
/// 收到对方任何消息也会立即消失，因此没有 stop 帧）
ProtocolFrame buildTypingFrame({required String senderDeviceId}) {
  return ProtocolFrame(
    type: MessageType.typing,
    metadata: {'senderDeviceId': senderDeviceId},
  );
}

/// 构建头像索取帧：发现对方广播的头像版本变新后发送（走 TCP 拉模式，
/// 无需 requestId 配对——响应自带版本号，按版本比较决定去留）
ProtocolFrame buildAvatarRequestFrame({required String senderDeviceId}) {
  return ProtocolFrame(
    type: MessageType.avatarRequest,
    metadata: {'senderDeviceId': senderDeviceId},
  );
}

/// 构建头像数据帧：payload 为 JPEG 字节；[cleared] 表示对方已清空头像。
ProtocolFrame buildAvatarDataFrame({
  required String senderDeviceId,
  required int avatarVersion,
  List<int>? avatarBytes,
  bool cleared = false,
}) {
  return ProtocolFrame(
    type: MessageType.avatarData,
    metadata: {
      'senderDeviceId': senderDeviceId,
      'avatarVersion': avatarVersion,
      if (cleared) 'cleared': true,
    },
    payload: avatarBytes ?? const [],
  );
}

/// 构建通话记录消息帧（主叫在通话结束后同步给被叫，走标准消息管线）
///
/// [result]：completed / cancelled / rejected / busy / timeout / failed
ProtocolFrame buildCallLogFrame({
  required String messageId,
  required String senderDeviceId,
  required int timestamp,
  required bool audioOnly,
  required int durationSec,
  required String result,
}) {
  return ProtocolFrame(
    type: MessageType.callLog,
    metadata: {
      'messageId': messageId,
      'senderDeviceId': senderDeviceId,
      'timestamp': timestamp,
      'audioOnly': audioOnly,
      'durationSec': durationSec,
      'result': result,
    },
  );
}

// ---------------------------------------------------------------------------
// 群聊帧（0x70 段，群主中心制）
//
// group 对象编码：{groupId, name, ownerDeviceId, epoch, lastSeq}
// members 编码：[{deviceId, role, joinedAt}]
// ---------------------------------------------------------------------------

/// 构建群邀请帧（群主拉人，LAN 信任模型下自动入群，不做审批）
ProtocolFrame buildGroupInviteFrame({
  required Map<String, dynamic> group,
  required List<Map<String, dynamic>> members,
  required int epoch,
}) {
  return ProtocolFrame(
    type: MessageType.groupInvite,
    metadata: {
      'group': group,
      'members': members,
      'epoch': epoch,
    },
  );
}

/// 构建群成员关系全量同步帧（变更时 + 成员重连时推；
/// 成员只接受来自群主且 epoch 更大的）
ProtocolFrame buildGroupMetaFrame({
  required Map<String, dynamic> group,
  required List<Map<String, dynamic>> members,
  required int epoch,
  required int lastSeq,
}) {
  return ProtocolFrame(
    type: MessageType.groupMeta,
    metadata: {
      'group': group,
      'members': members,
      'epoch': epoch,
      'lastSeq': lastSeq,
    },
  );
}

/// 构建踢出通知帧（被踢者本地把群标记"已被移出"，只读保留历史）
ProtocolFrame buildGroupKickedFrame({required String groupId}) {
  return ProtocolFrame(
    type: MessageType.groupKicked,
    metadata: {'groupId': groupId},
  );
}

/// 构建退群通知帧（成员 → 群主）
ProtocolFrame buildGroupLeaveFrame({required String groupId}) {
  return ProtocolFrame(
    type: MessageType.groupLeave,
    metadata: {'groupId': groupId},
  );
}

/// 构建群消息上行帧（成员 → 群主）。
/// content 部分字段命名与 [buildTextFrame] 一致：clientMsgId 即消息 id。
/// 媒体消息（[msgType] 为 'image'/'file'）带 [fileName]/[fileSize] 元数据，
/// 媒体字节走 [payload]（帧上限 50MB）；此时 [text] 填 fileName
///（与 1:1 content=fileName 的约定一致，也复用 text 非空校验）。
ProtocolFrame buildGroupMsgFrame({
  required String groupId,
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
  List<String>? mentions,
  List<int>? payload,
}) {
  return ProtocolFrame(
    type: MessageType.groupMsg,
    metadata: {
      'groupId': groupId,
      'senderDeviceId': senderDeviceId,
      'clientMsgId': clientMsgId,
      'timestamp': timestamp,
      'text': text,
      if (replyToMessageId != null) 'replyToMessageId': replyToMessageId,
      if (msgType != null) 'msgType': msgType,
      if (fileName != null) 'fileName': fileName,
      if (fileSize != null) 'fileSize': fileSize,
      if (audioDurationSeconds != null)
        'audioDurationSeconds': audioDurationSeconds,
      if (folderFileCount != null) 'folderFileCount': folderFileCount,
      // 被@成员 deviceId 列表；特殊值 'all' 表示@所有人
      if (mentions != null && mentions.isNotEmpty) 'mentions': mentions,
    },
    payload: payload ?? const [],
  );
}

/// 构建群消息扇出帧（群主 → 各成员；发给发送者本人即其送达确认）。
/// [serverTimestamp] 为群主侧时间，成员显示以它为准。
/// 媒体参数语义同 [buildGroupMsgFrame]。
ProtocolFrame buildGroupMsgFanoutFrame({
  required String groupId,
  required int groupSeq,
  required int serverTimestamp,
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
  List<String>? mentions,
  List<int>? payload,
}) {
  return ProtocolFrame(
    type: MessageType.groupMsgFanout,
    metadata: {
      'groupId': groupId,
      'groupSeq': groupSeq,
      'serverTimestamp': serverTimestamp,
      'senderDeviceId': senderDeviceId,
      'clientMsgId': clientMsgId,
      'timestamp': timestamp,
      'text': text,
      if (replyToMessageId != null) 'replyToMessageId': replyToMessageId,
      // 缺省即普通文本；system 为群事件系统消息（建群/加入/移出/退群）
      if (msgType != null) 'msgType': msgType,
      if (fileName != null) 'fileName': fileName,
      if (fileSize != null) 'fileSize': fileSize,
      if (audioDurationSeconds != null)
        'audioDurationSeconds': audioDurationSeconds,
      if (folderFileCount != null) 'folderFileCount': folderFileCount,
      // 被@成员 deviceId 列表；特殊值 'all' 表示@所有人
      if (mentions != null && mentions.isNotEmpty) 'mentions': mentions,
    },
    payload: payload ?? const [],
  );
}

/// 构建群消息送达回执帧（成员 → 群主）
ProtocolFrame buildGroupReceiptFrame({
  required String groupId,
  required int groupSeq,
}) {
  return ProtocolFrame(
    type: MessageType.groupReceipt,
    metadata: {
      'groupId': groupId,
      'groupSeq': groupSeq,
    },
  );
}

/// 构建群消息撤回请求帧（消息作者 → 群主）
ProtocolFrame buildGroupRecallFrame({
  required String groupId,
  required String clientMsgId,
}) {
  return ProtocolFrame(
    type: MessageType.groupRecall,
    metadata: {
      'groupId': groupId,
      'clientMsgId': clientMsgId,
    },
  );
}

/// 构建群消息撤回扇出帧（群主 → 全员，成员按 groupSeq 定位标记）
ProtocolFrame buildGroupRecallFanoutFrame({
  required String groupId,
  required int groupSeq,
}) {
  return ProtocolFrame(
    type: MessageType.groupRecallFanout,
    metadata: {
      'groupId': groupId,
      'groupSeq': groupSeq,
    },
  );
}

/// 构建群消息补拉请求帧（成员发现 seq 跳号 → 群主）
ProtocolFrame buildGroupSyncRequestFrame({
  required String groupId,
  required int afterSeq,
}) {
  return ProtocolFrame(
    type: MessageType.groupSyncRequest,
    metadata: {
      'groupId': groupId,
      'afterSeq': afterSeq,
    },
  );
}

/// 构建群消息补拉响应帧（群主 → 请求者，分页限量最多 200 条）。
/// [messages] 元素为扇出帧同款 metadata map（见 [buildGroupMsgFanoutFrame]）。
ProtocolFrame buildGroupSyncResponseFrame({
  required String groupId,
  required List<Map<String, dynamic>> messages,
}) {
  return ProtocolFrame(
    type: MessageType.groupSyncResponse,
    metadata: {
      'groupId': groupId,
      'messages': messages,
    },
  );
}
