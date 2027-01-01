import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/log_entry.dart';

/// In-memory ring buffer of core log lines, mirrored to a rotating log file.
class LogStore extends ChangeNotifier {
  LogStore({
    this.capacity = 5000,
    bool persist = true,
    this.maxFileBytes = 5 * 1024 * 1024,
    String? logFilePath,
  }) : _customFilePath = logFilePath {
    if (persist) _openFile();
  }

  final int capacity;
  final int maxFileBytes;
  final String? _customFilePath;
  int _writtenBytes = 0;
  final List<LogEntry> _entries = [];
  List<LogEntry> get entries => _entries;

  int _seq = 0;
  int get lastSeq => _seq;

  /// Lines received since the last clear (not capped by [capacity]).
  int totalLines = 0;
  int warnings = 0;
  int errors = 0;

  RandomAccessFile? _file;
  String? _filePath;

  /// Directory holding the log file (null on platforms without one).
  String? get directory =>
      _filePath == null ? null : File(_filePath!).parent.path;

  /// Path with the home directory shortened to "~".
  String get displayPath {
    final p = _filePath;
    if (p == null) return '—';
    final home = Platform.environment['HOME'];
    return home != null && p.startsWith(home)
        ? '~${p.substring(home.length)}'
        : p;
  }

  bool _scheduled = false;
  bool _disposed = false;

  void _openFile() {
    if (_customFilePath == null &&
        (kIsWeb ||
            !(Platform.isMacOS || Platform.isLinux || Platform.isWindows))) {
      return;
    }
    String path;
    if (_customFilePath != null) {
      path = _customFilePath;
    } else if (Platform.isWindows) {
      final base =
          Platform.environment['LOCALAPPDATA'] ??
          Platform.environment['APPDATA'];
      if (base == null || base.isEmpty) return;
      path = '$base\\Rentgen\\core.log';
    } else {
      final home = Platform.environment['HOME'];
      if (home == null) return;
      final dir = Platform.isMacOS
          ? '$home/Library/Logs/Rentgen'
          : '$home/.local/state/rentgen';
      path = '$dir/core.log';
    }
    try {
      final file = File(path);
      file.parent.createSync(recursive: true);
      if (file.existsSync() && file.lengthSync() >= maxFileBytes) {
        _rotateSync(file);
      }
      if (!file.existsSync()) file.createSync();
      _filePath = file.path;
      _writtenBytes = file.lengthSync();
      _file = file.openSync(mode: FileMode.append);
    } catch (_) {
      _filePath = null;
    }
  }

  void _rotateSync(File file) {
    final backup = File('${file.path}.1');
    try {
      if (backup.existsSync()) backup.deleteSync();
      if (file.existsSync()) file.renameSync(backup.path);
    } catch (_) {
      try {
        file.writeAsStringSync('');
      } catch (_) {}
    }
  }

  void _rotateIfNeeded() {
    final p = _filePath;
    if (p == null || _writtenBytes < maxFileBytes) return;
    try {
      _file?.closeSync();
    } catch (_) {}
    _file = null;
    try {
      final file = File(p);
      _rotateSync(file);
      if (!file.existsSync()) file.createSync();
      _writtenBytes = 0;
      _file = file.openSync(mode: FileMode.append);
    } catch (_) {
      _file = null;
    }
  }

  void add(LogEntry e) {
    e.seq = ++_seq;
    _entries.add(e);
    if (_entries.length > capacity) {
      _entries.removeRange(0, _entries.length - capacity);
    }
    totalLines++;
    if (e.level == LogLevel.warning) warnings++;
    if (e.level == LogLevel.error) errors++;
    final line = '$e\n';
    try {
      _file?.writeStringSync(line);
    } catch (_) {}
    _writtenBytes += line.length;
    if (_writtenBytes >= maxFileBytes) _rotateIfNeeded();
    // Coalesce bursts of lines into a single rebuild.
    if (!_scheduled && !_disposed) {
      _scheduled = true;
      scheduleMicrotask(() {
        _scheduled = false;
        if (!_disposed) notifyListeners();
      });
    }
  }

  void log(
    LogLevel level,
    String module,
    String message, {
    LogSource source = LogSource.core,
  }) {
    add(
      LogEntry(
        time: DateTime.now(),
        level: level,
        source: source,
        module: module,
        message: message,
      ),
    );
  }

  void clear() {
    _entries.clear();
    totalLines = 0;
    warnings = 0;
    errors = 0;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    try {
      _file?.closeSync();
    } catch (_) {}
    _file = null;
    super.dispose();
  }
}
