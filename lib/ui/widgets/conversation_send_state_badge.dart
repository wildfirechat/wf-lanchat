import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';

/// 会话列表行尾的"发送状态"小图标。
///
/// - [ConversationSendState.failed]：红色感叹号，表示有消息发送失败/被对方拒收，
///   需要进入会话重试或删除；
/// - [ConversationSendState.pending]：橙色时钟，表示有消息超过宽限期仍未发出
///   （典型：对方不在线，后台每 10s 自动重试），对方上线后会自动发送。
///
/// 状态由 [conversationSendStatesProvider] 提供（见 database.getConversationSendStates）。
class ConversationSendStateBadge extends StatelessWidget {
  const ConversationSendStateBadge({
    super.key,
    required this.state,
    this.size = 14,
  });

  /// 'failed' 或 'pending'（其它值不渲染）
  final String state;

  final double size;

  static const String failed = 'failed';
  static const String pending = 'pending';

  @override
  Widget build(BuildContext context) {
    final isFailed = state == failed;
    final tip = context.tr(
      isFailed ? 'sendFailedInConversation' : 'sendPendingInConversation',
    );
    return Tooltip(
      message: tip,
      child: Semantics(
        label: tip,
        child: Icon(
          isFailed ? Icons.error_outline : Icons.schedule,
          size: size,
          color: isFailed ? Colors.red : Colors.orange,
        ),
      ),
    );
  }
}
