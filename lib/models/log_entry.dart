enum LogLevel {
  debug('DEBUG'),
  info('INFO'),
  warning('WARNING'),
  error('ERROR');

  const LogLevel(this.tag);
  final String tag;
}

enum LogSource {
  core('Core'),
  access('Access'),
  dns('DNS');

  const LogSource(this.label);
  final String label;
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
      '$timeLabel ${level.tag.padRight(7)} [${source.label.toLowerCase()}] ${module.padRight(10)} $message';
}
