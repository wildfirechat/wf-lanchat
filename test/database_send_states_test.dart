import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wflanchat/services/database.dart';

/// 会话列表行尾发送状态图标的数据来源：
/// - failed    ：任意己方 failed/rejected 消息（优先级最高）
/// - pending   ：超过宽限期的己方 pending 消息（典型：对方不在线，等待自动重试）
void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  final now = DateTime.now().millisecondsSinceEpoch;

  Future<void> addMessage(
    String id,
    String conversationId, {
    required bool isMe,
    required String status,
    required int timestamp,
  }) {
    return db.insertMessage(MessagesCompanion.insert(
      id: id,
      conversationId: conversationId,
      senderDeviceId: isMe ? 'me' : 'peer',
      isMe: Value(isMe),
      type: 'text',
      content: const Value('hi'),
      status: Value(status),
      timestamp: timestamp,
    ));
  }

  test('发送失败/被拒收 → failed（不要求是最新消息）', () async {
    // 失败消息之后又有成功消息：仍提示
    await addMessage('a1', 'convA', isMe: true, status: 'failed', timestamp: now - 5000);
    await addMessage('a2', 'convA', isMe: true, status: 'sent', timestamp: now - 4000);
    // 被对方拒收（不可重试）同样算失败
    await addMessage('b1', 'convB', isMe: true, status: 'rejected', timestamp: now - 3000);
    // 对方消息失败不计入
    await addMessage('c1', 'convC', isMe: false, status: 'failed', timestamp: now - 2000);

    final states = await db.getConversationSendStates();
    expect(states, {'convA': 'failed', 'convB': 'failed'});
  });

  test('超过宽限期的 pending → pending（对方不在线等待自动重试）', () async {
    await addMessage('a1', 'convA', isMe: true, status: 'pending', timestamp: now - 10000);
    // 刚发出、还在宽限期内的 pending 不提示（正常发送毫秒级变 sent，避免图标闪烁）
    await addMessage('b1', 'convB', isMe: true, status: 'pending', timestamp: now);
    // 已发送/已送达不提示
    await addMessage('c1', 'convC', isMe: true, status: 'sent', timestamp: now - 9000);
    await addMessage('c2', 'convC', isMe: true, status: 'delivered', timestamp: now - 8000);

    final states = await db.getConversationSendStates();
    expect(states, {'convA': 'pending'});
  });

  test('failed 优先于 pending', () async {
    await addMessage('a1', 'convA', isMe: true, status: 'pending', timestamp: now - 10000);
    await addMessage('a2', 'convA', isMe: true, status: 'failed', timestamp: now - 9000);

    expect(await db.getConversationSendStates(), {'convA': 'failed'});
  });

  test('重试成功后状态消失', () async {
    await addMessage('a1', 'convA', isMe: true, status: 'failed', timestamp: now - 5000);
    expect(await db.getConversationSendStates(), {'convA': 'failed'});

    await db.updateMessageStatus('a1', 'sent');
    expect(await db.getConversationSendStates(), isEmpty);
  });

  test('清空会话后状态消失', () async {
    await addMessage('a1', 'convA', isMe: true, status: 'failed', timestamp: now - 5000);
    await db.clearConversationMessages('convA');
    expect(await db.getConversationSendStates(), isEmpty);
  });
}
