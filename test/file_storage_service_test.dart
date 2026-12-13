import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/services/file_storage_service.dart';

void main() {
  group('FileStorageService.conversationDirName', () {
    test('群会话 id 的冒号替换为下划线（Windows 非法字符）', () {
      expect(
        FileStorageService.conversationDirName(
          'group:55b0c94c-32cd-422d-b0ff-f16fd02dc028',
        ),
        'group_55b0c94c-32cd-422d-b0ff-f16fd02dc028',
      );
    });

    test('设备 id（十六进制指纹）保持不变', () {
      const deviceId = '0123456789abcdef0123456789abcdef';
      expect(FileStorageService.conversationDirName(deviceId), deviceId);
    });

    test('各平台非法字符统一替换为下划线', () {
      expect(
        FileStorageService.conversationDirName('a<b>c:d"e/f\\g|h?i*j'),
        'a_b_c_d_e_f_g_h_i_j',
      );
      expect(
        FileStorageService.conversationDirName('ctrl\u0000\u001f'),
        'ctrl__',
      );
    });

    test('去掉 Windows 不允许的结尾空格/点', () {
      expect(FileStorageService.conversationDirName('abc. . '), 'abc');
      expect(FileStorageService.conversationDirName('abc.'), 'abc');
    });

    test('结果为空时回退到固定名称', () {
      expect(FileStorageService.conversationDirName('...'), 'conversation');
      expect(FileStorageService.conversationDirName('  . '), 'conversation');
    });

    test('替换是幂等的（旧目录名再次处理不变）', () {
      final once = FileStorageService.conversationDirName('group:abc');
      expect(FileStorageService.conversationDirName(once), once);
    });
  });
}
