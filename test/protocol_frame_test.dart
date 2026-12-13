import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/protocol/protocol.dart';

List<int> _bytes(int length, int seed) =>
    List<int>.generate(length, (i) => (i + seed) & 0xFF);

void main() {
  group('FrameDecoder（零拷贝滑窗）', () {
    test('单帧编解码：metadata 与 payload 完整', () {
      final payload = Uint8List.fromList(_bytes(100, 1));
      final decoder = FrameDecoder()..add(encodeFrame(buildMediaFrame(
            type: MessageType.image,
            messageId: 'm1',
            senderDeviceId: 'd1',
            timestamp: 123,
            fileName: 'a.png',
            fileSize: payload.length,
            fileBytes: payload,
          )));

      final frame = decoder.decode();
      expect(frame, isNotNull);
      expect(frame!.type, MessageType.image);
      expect(frame.metadata['messageId'], 'm1');
      expect(frame.metadata['fileName'], 'a.png');
      expect(frame.payload, payload);
      expect(decoder.decode(), isNull);
    });

    test('一次 add 里的多帧连续解码，顺序与内容正确', () {
      final first = buildTextFrame(
        messageId: 'm1',
        senderDeviceId: 'd1',
        timestamp: 1,
        text: 'hello',
      );
      final second = buildTextFrame(
        messageId: 'm2',
        senderDeviceId: 'd1',
        timestamp: 2,
        text: 'world',
      );
      final decoder = FrameDecoder()
        ..add([...encodeFrame(first), ...encodeFrame(second)]);

      final a = decoder.decode();
      final b = decoder.decode();
      expect(a!.metadata['text'], 'hello');
      expect(b!.metadata['text'], 'world');
      expect(decoder.decode(), isNull);
      decoder
        ..add(encodeFrame(first))
        ..add(encodeFrame(second));
      expect(decoder.decode()!.metadata['text'], 'hello');
      expect(decoder.decode()!.metadata['text'], 'world');
    });

    test('逐字节投喂也能正确拼出帧', () {
      final payload = Uint8List.fromList(_bytes(4096, 7));
      final encoded = encodeFrame(buildMediaFrame(
        type: MessageType.file,
        messageId: 'm',
        senderDeviceId: 'd',
        timestamp: 0,
        fileName: 'f.bin',
        fileSize: payload.length,
        fileBytes: payload,
      ));

      final decoder = FrameDecoder();
      ProtocolFrame? decoded;
      for (final byte in encoded) {
        decoder.add([byte]);
        decoded ??= decoder.decode();
      }
      expect(decoded, isNotNull);
      expect(decoded!.metadata['fileName'], 'f.bin');
      expect(decoded.payload, payload);
    });

    test('大帧按不规则小段投喂，payload 不丢字节', () {
      const payloadLength = 3 * 1024 * 1024;
      final payload = Uint8List.fromList(_bytes(payloadLength, 3));
      final encoded = encodeFrame(buildMediaFrame(
        type: MessageType.file,
        messageId: 'big',
        senderDeviceId: 'd',
        timestamp: 0,
        fileName: 'big.bin',
        fileSize: payloadLength,
        fileBytes: payload,
      ));

      final decoder = FrameDecoder();
      var offset = 0;
      var step = 1;
      ProtocolFrame? frame;
      while (offset < encoded.length) {
        final end = (offset + step).clamp(0, encoded.length);
        decoder.add(encoded.sublist(offset, end));
        offset = end;
        step = (step * 7 + 13) % 65536 + 1;
        frame ??= decoder.decode();
      }
      expect(frame, isNotNull);
      expect(frame!.payload.length, payloadLength);
      expect(frame.payload, payload);
    });

    test('连续多帧近似流式投喂（模拟大文件分片）', () {
      const frameCount = 120;
      const chunkSize = 64 * 1024;
      final decoder = FrameDecoder();
      final decoded = <ProtocolFrame>[];
      final wire = BytesBuilder();

      for (var i = 0; i < frameCount; i++) {
        wire.add(encodeFrame(buildFileChunkFrame(
          messageId: 'm',
          chunkIndex: i,
          chunkBytes: Uint8List.fromList(
            List<int>.filled(chunkSize, i & 0xFF),
          ),
        )));
      }
      final all = wire.toBytes();

      // 按 32KB 投喂，每次 decode 到空为止
      for (var offset = 0; offset < all.length; offset += 32 * 1024) {
        final end = (offset + 32 * 1024).clamp(0, all.length);
        decoder.add(all.sublist(offset, end));
        while (true) {
          final frame = decoder.decode();
          if (frame == null) break;
          decoded.add(frame);
        }
      }

      expect(decoded.length, frameCount);
      for (var i = 0; i < frameCount; i++) {
        expect(decoded[i].metadata['chunkIndex'], i);
        expect(decoded[i].payload.length, chunkSize);
        expect(decoded[i].payload.first, i & 0xFF);
      }
    });

    test('非法帧头清空缓冲，之后仍能解析新帧', () {
      final decoder = FrameDecoder()..add([0, 0, 0, 0, 0x10, 0, 0, 0, 0]);
      expect(decoder.decode(), isNull);

      decoder.add(encodeFrame(buildTextFrame(
        messageId: 'm',
        senderDeviceId: 'd',
        timestamp: 0,
        text: 'ok',
      )));
      expect(decoder.decode()!.metadata['text'], 'ok');
    });

    test('元数据长度越界：丢弃坏帧，后续帧不受影响', () {
      // totalLength=9、metadataLength=100 的坏帧
      final bad = <int>[0, 0, 0, 9, MessageType.text.value, 0, 0, 0, 100];
      final good = encodeFrame(buildTextFrame(
        messageId: 'm',
        senderDeviceId: 'd',
        timestamp: 0,
        text: 'good',
      ));
      final decoder = FrameDecoder()..add([...bad, ...good]);
      expect(decoder.decode(), isNull);
      expect(decoder.decode()!.metadata['text'], 'good');
    });

    test('未知消息类型：丢弃该帧，后续帧不受影响', () {
      final unknown = <int>[
        0, 0, 0, 11, // totalLength = 9 + 2
        0xEE, // 未定义类型
        0, 0, 0, 2, // metadataLength
        0x7B, 0x7D, // "{}"
      ];
      final good = encodeFrame(buildTextFrame(
        messageId: 'm',
        senderDeviceId: 'd',
        timestamp: 0,
        text: 'good',
      ));
      final decoder = FrameDecoder()..add([...unknown, ...good]);
      expect(decoder.decode(), isNull);
      expect(decoder.decode()!.metadata['text'], 'good');
    });
  });

  group('文件夹消息协议', () {
    test('folder 清单帧：文件列表与总数完整往返', () {
      final frame = buildFolderManifestFrame(
        messageId: 'folder-1',
        senderDeviceId: 'd1',
        timestamp: 42,
        folderName: '我的资料',
        fileSize: 12,
        folderFileCount: 2,
        files: const [
          {'p': 'a.txt', 's': 5},
          {'p': 'sub/b.bin', 's': 7},
        ],
      );
      final decoded = (FrameDecoder()..add(encodeFrame(frame))).decode();
      expect(decoded, isNotNull);
      expect(decoded!.type, MessageType.folder);
      expect(decoded.metadata['fileName'], '我的资料');
      expect(decoded.metadata['folderName'], '我的资料');
      expect(decoded.metadata['folderFileCount'], 2);
      final files = decoded.metadata['folderFiles'] as List;
      expect(files.length, 2);
      expect((files[1] as Map)['p'], 'sub/b.bin');
      expect((files[1] as Map)['s'], 7);
    });

    test('fileMeta 帧：transferId / 文件夹路径字段往返', () {
      final frame = buildFileMetaFrame(
        messageId: 'folder-1',
        senderDeviceId: 'd1',
        timestamp: 42,
        fileName: 'sub/b.bin',
        fileSize: 7,
        chunkSize: 4,
        totalChunks: 2,
        mediaType: MessageType.folder,
        folderFileCount: 2,
        transferId: 'folder-1#1',
        folderMessageId: 'folder-1',
        folderName: '我的资料',
        folderPath: 'sub/b.bin',
        folderIndex: 1,
      );
      final decoded = (FrameDecoder()..add(encodeFrame(frame))).decode()!;
      expect(decoded.type, MessageType.fileMeta);
      expect(decoded.metadata['transferId'], 'folder-1#1');
      expect(decoded.metadata['folderMessageId'], 'folder-1');
      expect(decoded.metadata['folderPath'], 'sub/b.bin');
      expect(decoded.metadata['folderIndex'], 1);
      expect(decoded.metadata['mediaType'], MessageType.folder.value);
    });
  });
}
