import 'dart:io';

import 'package:path/path.dart' as p;

import '../protocol/protocol.dart';

/// 文件分片传输状态（接收端）：分片直写临时文件，
/// 不再整文件驻内存（旧实现分片列表 + assemble 拼接结果 = 2×文件大小峰值）。
class IncomingFileTransfer {
  final String messageId;
  final String senderDeviceId;
  final int timestamp;
  final String fileName;
  final int fileSize;
  final int chunkSize;
  final int totalChunks;
  final String conversationId;
  final MessageType mediaType;
  final String? replyToMessageId;

  /// 语音消息时长（秒），仅 mediaType 为 audio 时可能有值
  final int? audioDurationSeconds;

  /// 文件夹消息包含的文件数，仅 mediaType 为 folder 时可能有值
  final int? folderFileCount;

  /// 文件夹子文件：最终落盘路径（按相对路径算好，finalize 直接 rename 过去）
  final String? targetFilePath;

  /// 文件夹子文件所属的 folder 消息 id / 序号
  final String? folderMessageId;
  final int? folderIndex;

  /// 分片写入的临时文件路径（系统临时目录下的独立子目录，abort/finalize 后清理）
  final String tempPath;
  final RandomAccessFile _raf;
  final Set<int> _receivedIndexes = {};
  DateTime lastActivity;

  /// 分片写入串行队列（见 [addChunk]）
  Future<void> _writeChain = Future<void>.value();

  /// 已 finalize/abort：不再接受新分片，避免关闭文件后仍有写入
  bool _finalized = false;

  /// finalize 只执行一次（重复收尾时直接复用结果）
  Future<String>? _finalizeFuture;

  IncomingFileTransfer._({
    required this.messageId,
    required this.senderDeviceId,
    required this.timestamp,
    required this.fileName,
    required this.fileSize,
    required this.chunkSize,
    required this.totalChunks,
    required this.conversationId,
    required this.tempPath,
    required RandomAccessFile raf,
    this.mediaType = MessageType.file,
    this.replyToMessageId,
    this.audioDurationSeconds,
    this.folderFileCount,
    this.targetFilePath,
    this.folderMessageId,
    this.folderIndex,
  })  : _raf = raf,
        lastActivity = DateTime.now();

  /// 创建传输：在系统临时目录建独立子目录并打开临时文件
  static Future<IncomingFileTransfer> create({
    required String messageId,
    required String senderDeviceId,
    required int timestamp,
    required String fileName,
    required int fileSize,
    required int chunkSize,
    required int totalChunks,
    required String conversationId,
    MessageType mediaType = MessageType.file,
    String? replyToMessageId,
    int? audioDurationSeconds,
    int? folderFileCount,
    String? targetFilePath,
    String? folderMessageId,
    int? folderIndex,
  }) async {
    final dir = await Directory.systemTemp.createTemp('wflanchat_recv_');
    final tempPath = p.join(dir.path, '$messageId.part');
    final raf = await File(tempPath).open(mode: FileMode.write);
    return IncomingFileTransfer._(
      messageId: messageId,
      senderDeviceId: senderDeviceId,
      timestamp: timestamp,
      fileName: fileName,
      fileSize: fileSize,
      chunkSize: chunkSize,
      totalChunks: totalChunks,
      conversationId: conversationId,
      tempPath: tempPath,
      raf: raf,
      mediaType: mediaType,
      replyToMessageId: replyToMessageId,
      audioDurationSeconds: audioDurationSeconds,
      folderFileCount: folderFileCount,
      targetFilePath: targetFilePath,
      folderMessageId: folderMessageId,
      folderIndex: folderIndex,
    );
  }

  /// 写入一个分片：按 offset 直写临时文件；越界/重复片丢弃。
  ///
  /// 必须串行化：接收端 [TcpService] 派发帧时不会 await 上层处理
  /// （`onFrameReceived` 是同步回调，ChatService 侧是 `async void`），
  /// 一次 TCP 读取里解码出的多个 fileChunk 会并发调用本方法。而同一个
  /// [RandomAccessFile] 同一时刻只允许一个未完成的异步操作，并发调用会抛
  /// `FileSystemException: An async operation is currently pending`。
  ///
  /// 另外分片只有在写成功后才计入已收：若先记账再写，写入失败的片也会被
  /// 算作已收，`isComplete` 提前为真，接收端会 finalize 出一个截断文件
  ///（大图/大文件分片传输偶发"坏图"，小图单帧传输不受影响）。
  Future<void> addChunk(int index, List<int> bytes) {
    if (index < 0 || index >= totalChunks) return Future<void>.value();
    if (_finalized) return Future<void>.value();

    final op = _writeChain.then((_) async {
      // 排到队首时再判重：同片并发入队时，先入队的写完后这里直接跳过
      if (_receivedIndexes.contains(index)) return;
      await _raf.setPosition(index * chunkSize);
      await _raf.writeFrom(bytes);
      _receivedIndexes.add(index);
      lastActivity = DateTime.now();
    });
    // 单片的失败不能毒化整条链，否则后续分片全部不再写入
    _writeChain = op.catchError((Object _) {});
    return op;
  }

  /// 是否已收齐所有分片
  bool get isComplete => _receivedIndexes.length == totalChunks;

  /// 已接收分片数
  int get receivedChunks => _receivedIndexes.length;

  /// 收齐后落位：flush+close 后 rename 到 [targetPath]
  ///（临时目录与目标可能不同卷，rename 失败回退 copy+delete），
  /// 返回最终路径并清理临时目录。重复调用安全。
  Future<String> finalize(String targetPath) =>
      _finalizeFuture ??= _finalize(targetPath);

  Future<String> _finalize(String targetPath) async {
    _finalized = true;
    // 等已入队的写入全部完成，避免 close 时仍有 pending 的异步文件操作
    await _writeChain;
    await _raf.flush();
    await _raf.close();
    // 文件夹子文件的目标可能在多级子目录里，先补建父目录
    await File(targetPath).parent.create(recursive: true);
    final temp = File(tempPath);
    try {
      await temp.rename(targetPath);
    } on FileSystemException {
      await temp.copy(targetPath);
      await temp.delete();
    }
    await _cleanupDir();
    return targetPath;
  }

  /// 中止传输：关闭并删除临时文件（超时/拒绝/异常路径用）
  Future<void> abort() async {
    _finalized = true;
    await _writeChain;
    try {
      await _raf.close();
    } catch (_) {}
    try {
      await File(tempPath).delete();
    } catch (_) {}
    await _cleanupDir();
  }

  Future<void> _cleanupDir() async {
    try {
      await Directory(p.dirname(tempPath)).delete(recursive: true);
    } catch (_) {}
  }
}
