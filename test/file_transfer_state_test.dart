import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/protocol/protocol.dart';
import 'package:wflanchat/services/file_transfer_state.dart';

void main() {
  group('IncomingFileTransfer（临时文件方案）', () {
    test('乱序+重复分片写入，finalize 内容正确', () async {
      final t = await IncomingFileTransfer.create(
        messageId: 'msg-1',
        senderDeviceId: 'dev-peer',
        timestamp: 0,
        fileName: 'a.bin',
        fileSize: 10,
        chunkSize: 4,
        totalChunks: 3,
        conversationId: 'dev-peer',
      );
      // 乱序写入：1, 2（重复一次）, 0
      await t.addChunk(1, [4, 5, 6, 7]);
      await t.addChunk(2, [8, 9]);
      await t.addChunk(2, [8, 9]); // 重复片应丢弃
      expect(t.receivedChunks, 2);
      expect(t.isComplete, isFalse);
      await t.addChunk(0, [0, 1, 2, 3]);
      expect(t.isComplete, isTrue);

      final target =
          '${Directory.systemTemp.path}/wflanchat_test_finalize_${DateTime.now().microsecondsSinceEpoch}.bin';
      final path = await t.finalize(target);
      expect(await File(path).readAsBytes(),
          [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
      // 临时文件与临时目录已清理
      expect(File(t.tempPath).existsSync(), isFalse);
      expect(Directory(t.tempPath).parent.existsSync(), isFalse);
      await File(path).delete();
    });

    test('越界分片丢弃', () async {
      final t = await IncomingFileTransfer.create(
        messageId: 'msg-2',
        senderDeviceId: 'dev-peer',
        timestamp: 0,
        fileName: 'a.bin',
        fileSize: 8,
        chunkSize: 4,
        totalChunks: 2,
        conversationId: 'dev-peer',
      );
      await t.addChunk(-1, [0]);
      await t.addChunk(2, [0]);
      expect(t.receivedChunks, 0);
      await t.abort();
    });

    test('abort 清理临时文件与目录', () async {
      final t = await IncomingFileTransfer.create(
        messageId: 'msg-3',
        senderDeviceId: 'dev-peer',
        timestamp: 0,
        fileName: 'a.bin',
        fileSize: 8,
        chunkSize: 4,
        totalChunks: 2,
        conversationId: 'dev-peer',
      );
      final tempDir = Directory(t.tempPath).parent;
      await t.addChunk(0, [0, 1, 2, 3]);
      expect(tempDir.existsSync(), isTrue);
      await t.abort();
      expect(tempDir.existsSync(), isFalse);
    });

    test('lastActivity 随写入更新', () async {
      final t = await IncomingFileTransfer.create(
        messageId: 'msg-4',
        senderDeviceId: 'dev-peer',
        timestamp: 0,
        fileName: 'a.bin',
        fileSize: 4,
        chunkSize: 4,
        totalChunks: 1,
        conversationId: 'dev-peer',
      );
      final before = t.lastActivity;
      await Future.delayed(const Duration(milliseconds: 5));
      await t.addChunk(0, [1, 2, 3, 4]);
      expect(t.lastActivity.isAfter(before), isTrue);
      await t.abort();
    });

    // 回归：TcpService 派发帧不 await 上层处理，一次 TCP 读取里的多个
    // fileChunk 会并发调用 addChunk。旧实现并发操作同一个 RandomAccessFile
    // 会抛 "An async operation is currently pending"，且失败分片已被计为
    // 已收，导致 isComplete 提前为真、finalize 出截断文件（全屏截图等
    // >1MB 走分片传输的图片收到就是坏图）。
    test('并发写入分片：不报 async operation pending，内容与偏移正确', () async {
      const chunkSize = 64 * 1024;
      const totalChunks = 8;
      final t = await IncomingFileTransfer.create(
        messageId: 'msg-concurrent',
        senderDeviceId: 'dev-peer',
        timestamp: 0,
        fileName: 'big.png',
        fileSize: chunkSize * totalChunks,
        chunkSize: chunkSize,
        totalChunks: totalChunks,
        conversationId: 'dev-peer',
      );

      // 每片用片号填充，便于按偏移校验
      final futures = <Future<void>>[
        for (var i = 0; i < totalChunks; i++)
          t.addChunk(i, List<int>.filled(chunkSize, i)),
      ];
      await Future.wait(futures);

      expect(t.receivedChunks, totalChunks);
      expect(t.isComplete, isTrue);

      final target =
          '${Directory.systemTemp.path}/wflanchat_concurrent_${DateTime.now().microsecondsSinceEpoch}.bin';
      final path = await t.finalize(target);
      final bytes = await File(path).readAsBytes();
      expect(bytes.length, chunkSize * totalChunks);
      for (var i = 0; i < totalChunks; i++) {
        expect(bytes[i * chunkSize], i,
            reason: 'chunk $i 应写在偏移 ${i * chunkSize}');
      }
      expect(File(t.tempPath).existsSync(), isFalse);
      await File(path).delete();
    });

    test('finalize 会等待未 await 的分片写完', () async {
      final t = await IncomingFileTransfer.create(
        messageId: 'msg-finalize-pending',
        senderDeviceId: 'dev-peer',
        timestamp: 0,
        fileName: 'a.bin',
        fileSize: 8,
        chunkSize: 4,
        totalChunks: 2,
        conversationId: 'dev-peer',
      );
      // 故意不 await，模拟处理函数仍在写盘时上层就触发收尾
      t.addChunk(0, [0, 1, 2, 3]);
      t.addChunk(1, [4, 5, 6, 7]);

      final target =
          '${Directory.systemTemp.path}/wflanchat_pending_${DateTime.now().microsecondsSinceEpoch}.bin';
      final path = await t.finalize(target);
      expect(await File(path).readAsBytes(), [0, 1, 2, 3, 4, 5, 6, 7]);
      await File(path).delete();
    });

    test('同一分片并发写入只计一次', () async {
      final t = await IncomingFileTransfer.create(
        messageId: 'msg-dup',
        senderDeviceId: 'dev-peer',
        timestamp: 0,
        fileName: 'a.bin',
        fileSize: 8,
        chunkSize: 4,
        totalChunks: 2,
        conversationId: 'dev-peer',
      );
      await Future.wait([
        t.addChunk(0, [0, 1, 2, 3]),
        t.addChunk(0, [0, 1, 2, 3]),
      ]);
      expect(t.receivedChunks, 1);
      expect(t.isComplete, isFalse);
      await t.abort();
    });
  });

    test('文件夹子文件：finalize 自动补建多级父目录', () async {
      final root = await Directory.systemTemp.createTemp('wffolder_recv_');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final t = await IncomingFileTransfer.create(
        messageId: 'folder-1',
        senderDeviceId: 'dev-peer',
        timestamp: 0,
        fileName: 'deep/sub/c.txt',
        fileSize: 5,
        chunkSize: 5,
        totalChunks: 1,
        conversationId: 'dev-peer',
        mediaType: MessageType.folder,
        targetFilePath: '${root.path}/deep/sub/c.txt',
        folderMessageId: 'folder-1',
        folderIndex: 2,
      );
      await t.addChunk(0, [1, 2, 3, 4, 5]);
      final path = await t.finalize(t.targetFilePath!);
      expect(path, '${root.path}/deep/sub/c.txt');
      expect(await File(path).readAsBytes(), [1, 2, 3, 4, 5]);
    });
}
