import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/log_entry.dart';

/// In-memory ring buffer of core log lines, mirrored to a log file.
class LogStore extends ChangeNotifier {
  LogStore({this.capacity = 5000, bool persist = true}) {
    if (persist) _openFile();
  }

  final int capacity;
  final List<LogEntry> _entries = [];
  List<LogEntry> get entries => _entries;

  int _seq = 0;
  int get lastSeq => _seq;

  /// Lines received since the last clear (not capped by [capacity]).
  int totalLines = 0;
  int warnings = 0;
  int errors = 0;

  IOSink? _sink;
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

  void _openFile() {
    if (kIsWeb || !(Platform.isMacOS || Platform.isLinux)) return;
    final home = Platform.environment['HOME'];
    if (home == null) return;
    final dir = Platform.isMacOS
        ? '$home/Library/Logs/Rentgen'
        : '$home/.local/state/rentgen';
    try {
      Directory(dir).createSync(recursive: true);
      _filePath = '$dir/core.log';
      _sink = File(_filePath!).openWrite(mode: FileMode.append);
    } catch (_) {
      _filePath = null;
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
    _sink?.writeln(e.toString());
    // Coalesce bursts of lines into a single rebuild.
    if (!_scheduled) {
      _scheduled = true;
      scheduleMicrotask(() {
        _scheduled = false;
        notifyListeners();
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
    _sink?.close();
    super.dispose();
  }
}
