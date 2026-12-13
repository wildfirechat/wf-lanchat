import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// wf-voice 语音识别服务客户端（HTTP 离线识别接口）。
///
/// 接口见 wf-voice/docs/server-api.md §3.3：
/// `POST {server}/inference`，multipart/form-data，字段 `file`（音频文件）
/// 与 `language`（zh/en/yue/ja/ko/auto）；响应为 chunked 文本，每个语音段
/// 一行 `[<开始秒>-<结束秒>] <识别文本>`；业务错误以 HTTP 200 + JSON
/// `{"error": ...}` 返回，需解析响应体判断。
class VoiceTranscribeService {
  VoiceTranscribeService._();

  /// 上传 [filePath] 的音频进行识别，按服务端 chunked 推送逐段吐出识别文本
  /// （每段一条事件，去掉时间戳前缀）。识别不到内容时流为空；
  /// 失败抛 [VoiceTranscribeException]；取消订阅会中断请求并释放连接。
  static Stream<String> transcribeStream({
    required String serverUrl,
    required String filePath,
    String language = 'auto',
  }) async* {
    final file = File(filePath);
    if (!file.existsSync()) {
      throw VoiceTranscribeException('file not exists: $filePath');
    }

    final base = _normalizeBaseUrl(serverUrl);
    final uri = Uri.parse('$base/inference');

    final fileName = filePath.split(Platform.pathSeparator).last;
    final fileBytes = await file.readAsBytes();
    final body = _buildMultipartBody(
      fileField: 'file',
      fileName: fileName,
      fileBytes: fileBytes,
      textFields: {'language': language},
      boundary: _boundary,
    );

    final client = HttpClient();
    try {
      final request = await client
          .postUrl(uri)
          .timeout(const Duration(seconds: 15));
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$_boundary',
      );
      request.contentLength = body.length;
      request.add(body);
      final response =
          await request.close().timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        throw VoiceTranscribeException('HTTP ${response.statusCode}');
      }

      // 增量解码 + 按行切分：每识别完一段服务端推一行，收到即吐出。
      // 段间可能隔数秒（VAD 切段 + 推理），给足单段等待时间。
      var buffer = '';
      await for (final chunk in response
          .timeout(const Duration(seconds: 180))
          .transform(utf8.decoder)) {
        buffer += chunk;
        // 业务错误体是 JSON（'{' 开头），不是分段行，攒到流结束统一解析
        if (buffer.trimLeft().startsWith('{')) continue;
        while (true) {
          final lineEnd = buffer.indexOf('\n');
          if (lineEnd < 0) break;
          final text = _parseSegmentLine(buffer.substring(0, lineEnd));
          buffer = buffer.substring(lineEnd + 1);
          if (text.isNotEmpty) yield text;
        }
      }

      final trimmed = buffer.trim();
      if (trimmed.startsWith('{')) {
        // 业务错误：HTTP 200 + JSON error 体
        try {
          final json = jsonDecode(trimmed);
          if (json is Map && json['error'] != null) {
            throw VoiceTranscribeException('${json['error']}');
          }
        } on FormatException {
          // 非 JSON，按正常文本响应继续解析
        }
      } else {
        final text = _parseSegmentLine(buffer);
        if (text.isNotEmpty) yield text;
      }
    } on VoiceTranscribeException {
      rethrow;
    } catch (e) {
      throw VoiceTranscribeException('$e');
    } finally {
      client.close(force: true);
    }
  }

  static const String _boundary = '----wflanchatVoiceBoundary7MA4YWxkTrZu0gW';

  /// 去掉首尾空白与末尾 '/'；无 scheme 时补 http://
  static String _normalizeBaseUrl(String serverUrl) {
    var url = serverUrl.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'http://$url';
    }
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  static List<int> _buildMultipartBody({
    required String fileField,
    required String fileName,
    required List<int> fileBytes,
    required Map<String, String> textFields,
    required String boundary,
  }) {
    final builder = BytesBuilder();
    for (final entry in textFields.entries) {
      builder.add(utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="${entry.key}"\r\n\r\n'
        '${entry.value}\r\n',
      ));
    }
    builder.add(utf8.encode(
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="$fileField"; filename="$fileName"\r\n'
      'Content-Type: application/octet-stream\r\n\r\n',
    ));
    builder.add(fileBytes);
    builder.add(utf8.encode('\r\n--$boundary--\r\n'));
    return builder.toBytes();
  }

  /// 解析一行 `[0.00-2.35] 文本`，去掉时间戳前缀
  static String _parseSegmentLine(String line) {
    final pattern = RegExp(r'^\[[\d.\s\-+]+\]\s*');
    return line.replaceFirst(pattern, '').trim();
  }
}

/// 语音转文字失败（服务不可达、识别错误、音频缺失等）
class VoiceTranscribeException implements Exception {
  VoiceTranscribeException(this.message);

  final String message;

  @override
  String toString() => message;
}
