import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/utils/mention_utils.dart';

void main() {
  const allLabel = '所有人';
  final members = {
    'dev-a': '张三',
    'dev-b': '张三丰',
    'dev-c': '李四',
  };

  group('extractMentions', () {
    test('无@文本返回空', () {
      expect(extractMentions('你好', members, allLabel: allLabel), isEmpty);
    });

    test('单成员提及', () {
      expect(extractMentions('@李四 在吗', members, allLabel: allLabel),
          ['dev-c']);
    });

    test('多成员提及', () {
      final result =
          extractMentions('@张三 @李四 开会了', members, allLabel: allLabel);
      expect(result, containsAll(['dev-a', 'dev-c']));
    });

    test('昵称互为前缀时两者都能命中', () {
      final result =
          extractMentions('@张三丰 和 @张三 都看一下', members, allLabel: allLabel);
      expect(result, containsAll(['dev-a', 'dev-b']));
    });

    test('@所有人记 all', () {
      expect(extractMentions('@所有人 通知', members, allLabel: allLabel),
          [kMentionAllId]);
    });

    test('@所有人与成员可同时存在', () {
      final result =
          extractMentions('@所有人 特别是 @李四', members, allLabel: allLabel);
      expect(result, containsAll([kMentionAllId, 'dev-c']));
    });

    test('@不存在的昵称不计入', () {
      expect(extractMentions('@王五 在吗', members, allLabel: allLabel), isEmpty);
    });

    test('结果去重', () {
      expect(extractMentions('@李四 @李四', members, allLabel: allLabel),
          ['dev-c']);
    });
  });

  group('splitByMentions', () {
    test('无@文本整段返回', () {
      expect(splitByMentions('你好', {'张三'}), [
        (text: '你好', isMention: false),
      ]);
    });

    test('提及片段正确切分', () {
      expect(splitByMentions('喊 @张三 和 @李四 来', {'张三', '李四'}), [
        (text: '喊 ', isMention: false),
        (text: '@张三', isMention: true),
        (text: ' 和 ', isMention: false),
        (text: '@李四', isMention: true),
        (text: ' 来', isMention: false),
      ]);
    });

    test('昵称互为前缀时长的优先', () {
      expect(splitByMentions('@张三丰 早', {'张三', '张三丰'}), [
        (text: '@张三丰', isMention: true),
        (text: ' 早', isMention: false),
      ]);
    });

    test('@后不接已知昵称则不高亮', () {
      expect(splitByMentions('邮箱 a@b.com', {'张三'}), [
        (text: '邮箱 a@b.com', isMention: false),
      ]);
    });

    test('@所有人高亮', () {
      expect(splitByMentions('@所有人 看这里', {'所有人'}), [
        (text: '@所有人', isMention: true),
        (text: ' 看这里', isMention: false),
      ]);
    });

    test('空提及集合原样返回', () {
      expect(splitByMentions('@张三 早', {}), [
        (text: '@张三 早', isMention: false),
      ]);
    });
  });
}
