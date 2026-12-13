import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/ui/widgets/sticker/sticker_loader.dart';
import 'package:wflanchat/ui/widgets/sticker/sticker_pack.dart';

void main() {
  testWidgets('内置动态表情包可加载并解析为 Lottie', (tester) async {
    await tester.runAsync(() async {
      final pack = await StickerPack.load();
      expect(pack.stickerPaths, isNotEmpty);
      expect(pack.stickerPaths.every((p) => p.endsWith('.tgs')), isTrue);
      expect(pack.coverPath, endsWith('.tgs'));

      // 取第一个贴纸验证 gzip(.tgs) → Lottie 解析链路
      final composition =
          await StickerLoader.loadAsset(pack.stickerPaths.first);
      expect(composition.layers, isNotEmpty);
      expect(composition.duration.inMilliseconds, greaterThan(0));
    });
  });
}
