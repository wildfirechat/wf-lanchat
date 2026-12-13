import 'dart:developer' as developer;

/// 日志等级
enum LogLevel { verbose, debug, info, warn, error, off }

/// 简易日志工具
///
/// 使用 Dart VM 的 `log` 函数输出，带模块标签，便于调试定位。
/// 所有日志统一从这里输出，后续可方便切换为文件日志或关闭。
class Logger {
  final String name;

  /// 全局最低输出等级：低于该等级的日志直接丢弃。
  ///
  /// 默认 INFO，即不输出 DEBUG / VERBOSE。
  /// 排查问题时改为 [LogLevel.debug]（在 main() 里或这里改都可以），
  /// 设为 [LogLevel.off] 可关闭全部日志。
  static LogLevel minLevel = LogLevel.info;

  Logger(this.name);

  void v(String message) => _log(LogLevel.verbose, 'VERBOSE', message);
  void d(String message) => _log(LogLevel.debug, 'DEBUG', message);
  void i(String message) => _log(LogLevel.info, 'INFO', message);
  void w(String message) => _log(LogLevel.warn, 'WARN', message);
  void e(String message, [Object? error, StackTrace? stack]) => _log(
      LogLevel.error,
      'ERROR',
      '$message${error != null ? ' | error=$error' : ''}${stack != null ? '\n$stack' : ''}');

  void _log(LogLevel level, String label, String message) {
    if (level.index < minLevel.index) return;
    developer.log('[$label] $message', name: name);
  }
}
