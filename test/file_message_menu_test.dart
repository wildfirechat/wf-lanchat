import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/models/my_device_info.dart';
import 'package:wflanchat/providers/chat_providers.dart';
import 'package:wflanchat/services/database.dart';
import 'package:wflanchat/services/file_transfer_progress.dart';
import 'package:wflanchat/ui/widgets/message_bubble.dart';

void main() {
  testWidgets('PC 文件消息右键菜单前三项为打开、打开文件目录、另存为', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('wflan_file_menu_test');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final file = File('${tempDir.path}/report.txt');
    file.writeAsStringSync('test');

    final message = Message(
      id: 'file-message-1',
      conversationId: 'peer-1',
      senderDeviceId: 'me',
      isMe: true,
      type: 'file',
      fileName: 'report.txt',
      filePath: file.path,
      status: 'done',
      retryCount: 0,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          transferProgressProvider.overrideWith(
            (ref, messageId) => Stream<FileTransferProgress?>.value(null),
          ),
          avatarPathsProvider.overrideWith(
            (ref) => Stream.value(<String, String>{}),
          ),
          myDeviceInfoProvider.overrideWith(
            (ref) async => MyDeviceInfo(
              deviceId: 'me',
              displayName: 'Me',
              deviceName: 'Test Device',
              platform: 'Test',
              createdAt: DateTime(2026),
            ),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: Center(child: MessageBubble(message: message)),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.text('report.txt'), buttons: kSecondaryButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final open = find.text('打开');
    final openLocation = find.text('打开文件目录');
    final saveAs = find.text('另存为');
    expect(open, findsOneWidget);
    expect(openLocation, findsOneWidget);
    expect(saveAs, findsOneWidget);

    final openY = tester.getTopLeft(open).dy;
    final openLocationY = tester.getTopLeft(openLocation).dy;
    final saveAsY = tester.getTopLeft(saveAs).dy;
    expect(openY, lessThan(openLocationY));
    expect(openLocationY, lessThan(saveAsY));
  });
}
