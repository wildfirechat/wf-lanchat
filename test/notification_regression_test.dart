import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/services/app_visibility_service.dart';
import 'package:wflanchat/services/notification_service.dart';

void main() {
  group('notificationIdFor', () {
    test('同一会话稳定、非负，且不同会话尽量不冲突', () {
      final first = NotificationService.notificationIdFor('device-a');
      final again = NotificationService.notificationIdFor('device-a');
      expect(first, again);
      expect(first, greaterThanOrEqualTo(0));
      expect(first, lessThan(0x80000000));
      expect(
        NotificationService.notificationIdFor('group:abc'),
        isNot(first),
      );
    });
  });

  group('AppVisibilityService', () {
    test('前台状态只在变化时推送', () async {
      final service = AppVisibilityService.instance;
      service.setForeground(true);
      final events = <bool>[];
      final sub = service.foregroundStream.listen(events.add);
      addTearDown(() async {
        await sub.cancel();
        service.setForeground(true);
      });

      service.setForeground(false);
      service.setForeground(false);
      service.setForeground(true);
      await Future<void>.delayed(Duration.zero);

      expect(events, [false, true]);
    });
  });
}
