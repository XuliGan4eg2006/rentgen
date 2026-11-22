import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/log_entry.dart';
import 'http.dart';
import 'paths.dart';

/// Bytes/second measured over the last sampling interval.
class TrafficSample {
  const TrafficSample(this.downBps, this.upBps);
  final double downBps;
  final double upBps;
}

class CoreStartException implements Exception {
  CoreStartException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Abstraction over the xray-core process, so tests can use a fake.
abstract interface class ProxyCore {
  /// Starts xray with [config]; completes once the SOCKS inbound accepts
  /// connections on [readyPort].
  Future<void> start(Map<String, dynamic> config, {required int readyPort, required int metricsPort});
  Future<void> stop();

  int? get pid;
  bool get isRunning;

  /// Traffic samples roughly once a second while running.
  Stream<TrafficSample> get traffic;

  /// Core / access / DNS log lines.
  Stream<LogEntry> get logs;

  /// Fires with the exit code when the process dies without [stop].
  Stream<int> get crashes;
}

/// Runs the real `xray` binary as a child process.
class XrayCore implements ProxyCore {
  XrayCore(this.paths);
  final AppPaths paths;

  Process? _process;
  bool _stopping = false;
  Timer? _statsTimer;
  int? _lastUp, _lastDown;
  DateTime? _lastAt;

  final _traffic = StreamController<TrafficSample>.broadcast();
  final _logs = StreamController<LogEntry>.broadcast();
  final _crashes = StreamController<int>.broadcast();
  final _recent = <String>[];

  @override
  Stream<TrafficSample> get traffic => _traffic.stream;
  @override
  Stream<LogEntry> get logs => _logs.stream;
  @override
  Stream<int> get crashes => _crashes.stream;
  @override
  int? get pid => _process?.pid;
  @override
  bool get isRunning => _process != null;

  void _emit(LogLevel level, String module, String message, [LogSource source = LogSource.core]) {
    _logs.add(LogEntry(time: DateTime.now(), level: level, source: source, module: module, message: message));
  }

  /// Kills an xray left over from a previous run of the app.
  Future<void> killOrphan() async {
    final f = File(paths.pidFile);
    if (!f.existsSync()) return;
    final pid = int.tryParse(f.readAsStringSync().trim());
    f.deleteSync();
    if (pid == null || Platform.isWindows) return;
    final ps = await Process.run('ps', ['-p', '$pid', '-o', 'comm=']);
    if (ps.stdout.toString().trim().endsWith('xray')) {
      Process.killPid(pid);
      _emit(LogLevel.info, 'core', 'stopped leftover Xray-core (PID $pid)');
    }
  }

  @override
  Future<void> start(Map<String, dynamic> config, {required int readyPort, required int metricsPort}) async {
    if (_process != null) await stop();
    if (!File(paths.xrayBinary).existsSync()) {
      throw CoreStartException('Xray-core is not installed');
    }
    for (final port in {readyPort, metricsPort}) {
      if (await _portInUse(port)) {
        throw CoreStartException('Port $port is already in use — another proxy app may be running');
      }
    }

    await paths.runDir.create(recursive: true);
    final cfg = File(paths.runConfig);
    await cfg.writeAsString(jsonEncode(config));
    if (!Platform.isWindows) await Process.run('chmod', ['600', cfg.path]);

    _recent.clear();
    _stopping = false;
    final p = await Process.start(
      paths.xrayBinary,
      ['run', '-c', cfg.path],
      environment: {'XRAY_LOCATION_ASSET': paths.coreDir.path},
      workingDirectory: paths.coreDir.path,
    );
    _process = p;
    await File(paths.pidFile).writeAsString('${p.pid}');
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(_onLine);
    p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(_onLine);

    var exited = false;
    int? exitCode;
    unawaited(p.exitCode.then((code) {
      exited = true;
      exitCode = code;
      if (identical(_process, p)) {
        _process = null;
        _statsTimer?.cancel();
        if (!_stopping) {
          _emit(LogLevel.error, 'core', 'Xray-core exited unexpectedly (code $code)');
          _crashes.add(code);
        }
      }
      File(paths.pidFile).delete().ignore();
    }));

    // Wait until the SOCKS inbound accepts connections.
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(deadline)) {
      if (exited) {
        final tail = _recent.where((l) => l.contains('Failed') || l.contains('[Error]') || l.contains('failed')).toList();
        throw CoreStartException(
          tail.isNotEmpty ? _shorten(tail.last) : 'Xray-core exited with code $exitCode',
        );
      }
      if (await _portInUse(readyPort)) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!exited && !await _portInUse(readyPort)) {
      await stop();
      throw CoreStartException('Xray-core did not open port $readyPort in time');
    }

    _lastUp = _lastDown = null;
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) => _pollStats(metricsPort));
  }

  String _shorten(String line) {
    final m = RegExp(r'\] (.*)$').firstMatch(line);
    final s = m?.group(1) ?? line;
    return s.length > 240 ? '${s.substring(0, 240)}…' : s;
  }

  Future<bool> _portInUse(int port) async {
    try {
      final s = await Socket.connect('127.0.0.1', port, timeout: const Duration(milliseconds: 300));
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _pollStats(int metricsPort) async {
    try {
      final body = await httpGetString(
        Uri.parse('http://127.0.0.1:$metricsPort/debug/vars'),
        timeout: const Duration(milliseconds: 800),
      );
      final stats = (jsonDecode(body) as Map)['stats'] as Map?;
      final inbound = (stats?['inbound'] as Map?) ?? const {};
      var up = 0, down = 0;
      for (final v in inbound.values) {
        if (v is Map) {
          up += (v['uplink'] as num?)?.toInt() ?? 0;
          down += (v['downlink'] as num?)?.toInt() ?? 0;
        }
      }
      final now = DateTime.now();
      if (_lastUp != null && _lastAt != null) {
        final dt = now.difference(_lastAt!).inMilliseconds / 1000;
        if (dt > 0) {
          _traffic.add(TrafficSample(
            ((down - _lastDown!).clamp(0, 1 << 62)) / dt,
            ((up - _lastUp!).clamp(0, 1 << 62)) / dt,
          ));
        }
      }
      _lastUp = up;
      _lastDown = down;
      _lastAt = now;
    } catch (_) {
      // metrics not ready yet
    }
  }

  static final _lineRe = RegExp(
    r'^\d{4}/\d\d/\d\d (\d\d:\d\d:\d\d(?:\.\d+)?) (?:\[(Debug|Info|Warning|Error)\] )?(?:\[\d+\] )?(.*)$',
  );

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    _recent.add(line);
    if (_recent.length > 40) _recent.removeAt(0);

    final m = _lineRe.firstMatch(line);
    if (m == null) {
      _emit(LogLevel.info, 'core', line.trim());
      return;
    }
    final level = switch (m.group(2)) {
      'Debug' => LogLevel.debug,
      'Warning' => LogLevel.warning,
      'Error' => LogLevel.error,
      _ => LogLevel.info,
    };
    var msg = m.group(3)!;

    // Access log: "from 127.0.0.1:1234 accepted tcp:host:443 [socks -> proxy]"
    if (m.group(2) == null && RegExp(r'^from \S+ (accepted|rejected) ').hasMatch(msg)) {
      _emit(LogLevel.info, 'access', msg, LogSource.access);
      return;
    }
    // DNS log without level: "UDP:8.8.8.8:53 got answer: …"
    if (m.group(2) == null && msg.contains(' got answer: ')) {
      _emit(LogLevel.info, 'dns', msg, LogSource.dns);
      return;
    }

    var module = 'core';
    final mod = RegExp(r'^([a-z0-9_]+(?:/[a-z0-9_]+)*): ').firstMatch(msg);
    if (mod != null) {
      final parts = mod.group(1)!.split('/');
      module = parts.first == 'proxy' && parts.length > 1 ? parts[1] : parts.last;
      msg = msg.substring(mod.end);
    }
    final source = mod != null && mod.group(1)!.startsWith('app/dns') ? LogSource.dns : LogSource.core;
    _emit(level, module, msg, source);
  }

  @override
  Future<void> stop() async {
    final p = _process;
    _statsTimer?.cancel();
    if (p == null) return;
    _stopping = true;
    p.kill(ProcessSignal.sigterm);
    try {
      await p.exitCode.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      p.kill(ProcessSignal.sigkill);
      await p.exitCode;
    }
    _process = null;
    _emit(LogLevel.info, 'core', 'Xray-core stopped (PID ${p.pid})');
  }
}
