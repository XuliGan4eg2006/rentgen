import '../l10n/app_strings.dart';

enum LogLevel {
  debug('DEBUG'),
  info('INFO'),
  warning('WARNING'),
  error('ERROR');

  const LogLevel(this.tag);
  final String tag;
}

enum LogSource {
  core,
  access,
  dns;

  String get label => switch (this) {
    LogSource.core => tr('Core', ru: 'Ядро', zh: '核心'),
    LogSource.access => tr('Access', ru: 'Доступ', zh: '访问'),
    LogSource.dns => 'DNS',
  };
}

class LogEntry {
  LogEntry({
    required this.time,
    required this.level,
    required this.source,
    required this.module,
    required this.message,
  });

  /// Monotonic sequence number assigned by the store.
  int seq = 0;
  final DateTime time;
  final LogLevel level;
  final LogSource source;
  final String module;
  final String message;

  String get timeLabel {
    String p(int v, [int w = 2]) => v.toString().padLeft(w, '0');
    return '${p(time.hour)}:${p(time.minute)}:${p(time.second)}.${p(time.millisecond, 3)}';
  }

  @override
  String toString() =>
      '$timeLabel ${level.tag.padRight(7)} [${source.name}] ${module.padRight(10)} $message';
}
