import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../services/chat_service.dart';

/// 文件接收确认对话框：接收方关闭"自动接收文件"后，
/// ChatService.fileRequestStream 推来的请求在这里确认（接收/拒绝）。
Future<void> showFileReceiveDialog(
  BuildContext context,
  ChatService service,
  FileReceiveRequest request,
) async {
  final senderName = request.senderName.isNotEmpty
      ? request.senderName
      : context.tr('user');
  final accepted = await showDialog<bool>(
    context: context,
    // 不点按钮不允许关闭（误触空白按拒绝处理的语义不明确）
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      title: Text(
        dialogContext.trp('fileReceiveRequest', {'name': senderName}),
      ),
      content: Text(
        '${request.fileName}\n${_formatFileSize(request.fileSize)}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(dialogContext.tr('reject')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(dialogContext.tr('accept')),
        ),
      ],
    ),
  );
  service.respondFileRequest(request.messageId, accepted ?? false);
}

String _formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}
