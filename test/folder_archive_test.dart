import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wflanchat/services/folder_archive_service.dart';

void main() {
  test('listFiles 递归列出相对路径与大小', () async {
    final src = await Directory.systemTemp.createTemp('wffolder_list_');
    addTearDown(() async {
      if (await src.exists()) await src.delete(recursive: true);
    });

    await File(p.join(src.path, 'a.txt')).writeAsString('hello');
    await Directory(p.join(src.path, 'sub', 'deep')).create(recursive: true);
    await File(p.join(src.path, 'sub', 'b.bin')).writeAsBytes([1, 2, 3, 4]);
    await File(p.join(src.path, 'sub', 'deep', 'c.txt')).writeAsString('c');

    final entries = await FolderArchiveService().listFiles(src.path);
    expect(entries.map((e) => e.path).toList(), [
      'a.txt',
      'sub/b.bin',
      'sub/deep/c.txt',
    ]);
    expect(entries.map((e) => e.size).toList(), [5, 4, 1]);
  });

  test('解包旧版 zip 文件夹消息，内容一致', () async {
    final src = await Directory.systemTemp.createTemp('wffolder_src_');
    final out = await Directory.systemTemp.createTemp('wffolder_out_');
    final zipPath = p.join(src.parent.path,
        'wffolder_${DateTime.now().microsecondsSinceEpoch}.zip');
    addTearDown(() async {
      if (await src.exists()) await src.delete(recursive: true);
      if (await out.exists()) await out.delete(recursive: true);
      final zip = File(zipPath);
      if (await zip.exists()) await zip.delete();
    });

    await File(p.join(src.path, 'a.txt')).writeAsString('hello');
    await Directory(p.join(src.path, 'sub')).create();
    await File(p.join(src.path, 'sub', 'b.bin')).writeAsBytes([1, 2, 3, 4]);

    final encoder = ZipFileEncoder()..create(zipPath);
    await encoder.addFile(File(p.join(src.path, 'a.txt')));
    await encoder.addFile(File(p.join(src.path, 'sub', 'b.bin')), 'sub/b.bin');
    await encoder.close();

    final files = await FolderArchiveService().extract(zipPath, out.path);
    final names = files.map((f) => p.relative(f.path, from: out.path)).toSet();
    expect(names, containsAll(['a.txt', p.join('sub', 'b.bin')]));
    expect(await File(p.join(out.path, 'a.txt')).readAsString(), 'hello');
    expect(
      await File(p.join(out.path, 'sub', 'b.bin')).readAsBytes(),
      [1, 2, 3, 4],
    );
  });

  test('ensureExtracted 复用已解压目录', () async {
    final src = await Directory.systemTemp.createTemp('wffolder_src2_');
    final zipPath = p.join(src.parent.path,
        'wffolder2_${DateTime.now().microsecondsSinceEpoch}.zip');
    addTearDown(() async {
      if (await src.exists()) await src.delete(recursive: true);
      final zip = File(zipPath);
      if (await zip.exists()) await zip.delete();
    });
    await File(p.join(src.path, 'x.txt')).writeAsString('x');
    final encoder = ZipFileEncoder()..create(zipPath);
    await encoder.addFile(File(p.join(src.path, 'x.txt')));
    await encoder.close();

    final service = FolderArchiveService();
    final dir1 = await service.ensureExtracted(zipPath, '我的文件夹');
    addTearDown(() async {
      final dir = Directory(dir1);
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final dir2 = await service.ensureExtracted(zipPath, '我的文件夹');
    expect(dir1, dir2);
    expect(await File(p.join(dir1, 'x.txt')).exists(), isTrue);
  });
}
