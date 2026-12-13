// 会话摘要标记编解码校验：服务层写语言中立标记，展示层按当前语言解析，
// 非标记串（用户文本/旧版本已本地化文本）原样透传。
import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/l10n/app_strings.dart';
import 'package:wflanchat/utils/conversation_preview.dart';

String _t(String tag, String key) => lookupString(tag, key);

String _tp(String tag, String key, Map<String, String> params) {
  var result = lookupString(tag, key);
  params.forEach((k, v) => result = result.replaceAll('{$k}', v));
  return result;
}

String resolveZh(String preview) => resolvePreview(
      preview,
      t: (k) => _t('zh', k),
      tp: (k, p) => _tp('zh', k, p),
    );

String resolveEn(String preview) => resolvePreview(
      preview,
      t: (k) => _t('en', k),
      tp: (k, p) => _tp('en', k, p),
    );

void main() {
  group('媒体摘要标记', () {
    test('图片/语音按语言解析', () {
      expect(resolveZh(previewMarkerImage()), _t('zh', 'labelImage'));
      expect(resolveEn(previewMarkerImage()), _t('en', 'labelImage'));
      expect(resolveZh(previewMarkerAudio()), _t('zh', 'labelAudio'));
      expect(resolveEn(previewMarkerAudio()), _t('en', 'labelAudio'));
    });

    test('文件标记带文件名', () {
      expect(
        resolveZh(previewMarkerFile('2.p8')),
        '${_t('zh', 'labelFile')} 2.p8',
      );
    });
  });

  group('通话记录摘要标记', () {
    test('接通按主叫/被叫视角解析', () {
      final outgoing = previewMarkerCall(
        audioOnly: false,
        durationSec: 13,
        result: 'completed',
        isMe: true,
      );
      expect(resolveZh(outgoing), '${_t('zh', 'videoCall')} 00:13');
      expect(resolveEn(outgoing), '${_t('en', 'videoCall')} 00:13');
    });

    test('取消/未接按视角区分', () {
      final missed = previewMarkerCall(
        audioOnly: true,
        durationSec: 0,
        result: 'cancelled',
        isMe: false,
      );
      expect(
        resolveZh(missed),
        '${_t('zh', 'voiceCall')} ${_t('zh', 'callMissed')}',
      );
    });
  });

  group('群系统消息摘要标记', () {
    test('结构化事件按语言渲染', () {
      final marker = previewMarkerGroupSystem('{"sys":"created"}');
      expect(resolveZh(marker), _t('zh', 'sysGroupCreated'));
      expect(resolveEn(marker), _t('en', 'sysGroupCreated'));
    });
  });

  group('非标记串透传', () {
    test('用户文本原样返回', () {
      expect(resolveZh('你好'), '你好');
      // 旧版本已本地化的摘要无法还原语言，原样展示
      expect(resolveZh('視訊通話 00:13'), '視訊通話 00:13');
    });

    test('isPreviewMarker 判定', () {
      expect(isPreviewMarker(previewMarkerImage()), isTrue);
      expect(isPreviewMarker('你好'), isFalse);
    });
  });
}
