/// 文件传输进度
class FileTransferProgress {
  final String messageId;
  final String conversationId;
  final bool isUpload; // true: 发送端上传，false: 接收端下载
  final int totalBytes;
  final int transferredBytes;
  final bool completed;
  final bool failed;

  const FileTransferProgress({
    required this.messageId,
    required this.conversationId,
    required this.isUpload,
    required this.totalBytes,
    required this.transferredBytes,
    this.completed = false,
    this.failed = false,
  });

  double get ratio {
    if (totalBytes <= 0) return 0;
    final value = transferredBytes / totalBytes;
    return value < 0 ? 0 : (value > 1 ? 1 : value);
  }

  int get percent => (ratio * 100).round();
}
