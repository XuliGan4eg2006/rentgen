import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/core_activity.dart';
import '../models/log_entry.dart';
import 'config_builder.dart';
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
  Future<void> start(
    Map<String, dynamic> config, {
    required int readyPort,
    required int metricsPort,
    int? apiPort,
  });
  Future<void> stop();

  int? get pid;
  bool get isRunning;

  /// Traffic samples roughly once a second while running.
  Stream<TrafficSample> get traffic;

  /// Live core transparency snapshots (balancer targets, observatory pings,
  /// per-outbound traffic and recent routes).
  Stream<CoreActivity> get activity;

  /// Core / access / DNS log lines.
  Stream<LogEntry> get logs;

  /// Fires with the exit code when the process dies without [stop].
  Stream<int> get crashes;

  /// Pins [balancerTag] to [targetTag] via Xray's `RoutingService`, or resets
  /// to automatic selection when [targetTag] is null.
  Future<void> overrideBalancer(String balancerTag, String? targetTag);

  /// Releases timers, HTTP clients, and stream controllers.
  void dispose();
}

/// Runs the real `xray` binary as a child process.
class XrayCore implements ProxyCore {
  XrayCore(this.paths);
  final AppPaths paths;

  Process? _process;
  HttpClient? _metricsClient;
  bool _stopping = false;
  Timer? _statsTimer;
  Timer? _balancerTimer;
  Timer? _activityDebounce;
  bool _pollingBalancers = false;
  int? _lastUp, _lastDown;
  DateTime? _lastAt;
  int? _apiPort;

  CoreConfigMeta _meta = const CoreConfigMeta();
  List<BalancerInfo> _balancers = const [];
  Map<String, OutboundObservation> _observations = const {};
  final Map<String, ({int up, int down})> _lastOutBytes = {};
  DateTime? _lastOutAt;
  Map<String, OutboundTraffic> _outboundTraffic = const {};
  String? _lastProxyOutbound;
  DateTime? _lastProxyOutboundAt;
  String? _probingTag;
  DateTime? _probingUntil;
  DateTime? _lastProbeAt;
  String _lastProbeError = '';
  int _proxyConns = 0;
  int _directConns = 0;
  int _blockConns = 0;
  int _rejectedConns = 0;
  int? _memAllocBytes;
  String? _lastActiveOutbound;
  final List<CoreRouteEvent> _recentRoutes = [];
  final List<CoreDnsEvent> _recentDns = [];
  final List<CoreErrorEvent> _recentErrors = [];
  final List<CoreSwitchEvent> _switchHistory = [];

  final _traffic = StreamController<TrafficSample>.broadcast();
  final _activity = StreamController<CoreActivity>.broadcast();
  final _logs = StreamController<LogEntry>.broadcast();
  final _crashes = StreamController<int>.broadcast();
  final _recent = <String>[];

  @override
  Stream<TrafficSample> get traffic => _traffic.stream;
  @override
  Stream<CoreActivity> get activity => _activity.stream;
  @override
  Stream<LogEntry> get logs => _logs.stream;
  @override
  Stream<int> get crashes => _crashes.stream;
  @override
  int? get pid => _process?.pid;
  @override
  bool get isRunning => _process != null;

  void _emit(
    LogLevel level,
    String module,
    String message, [
    LogSource source = LogSource.core,
  ]) {
    if (_logs.isClosed) return;
    _logs.add(
      LogEntry(
        time: DateTime.now(),
        level: level,
        source: source,
        module: module,
        message: message,
      ),
    );
  }

  /// Kills an xray left over from a previous run of the app.
  Future<void> killOrphan() async {
    final f = File(paths.pidFile);
    if (!f.existsSync()) return;
    final pid = int.tryParse(f.readAsStringSync().trim());
    f.deleteSync();
    if (pid == null) return;
    if (Platform.isWindows) {
      try {
        final r = await Process.run('tasklist', ['/FI', 'PID eq $pid', '/FO', 'CSV', '/NH']);
        if (r.stdout.toString().toLowerCase().contains('xray.exe')) {
          await Process.run('taskkill', ['/PID', '$pid', '/F']);
          _emit(LogLevel.info, 'core', 'stopped leftover Xray-core (PID $pid)');
        }
      } catch (_) {}
      return;
    }
    final ps = await Process.run('ps', ['-p', '$pid', '-o', 'comm=']);
    if (ps.stdout.toString().trim().endsWith('xray')) {
      Process.killPid(pid);
      _emit(LogLevel.info, 'core', 'stopped leftover Xray-core (PID $pid)');
    }
  }

  void _resetActivity({CoreConfigMeta meta = const CoreConfigMeta()}) {
    _meta = meta;
    _balancers = [...meta.balancers];
    _observations = const {};
    _lastOutBytes.clear();
    _lastOutAt = null;
    _outboundTraffic = const {};
    _lastProxyOutbound = null;
    _lastProxyOutboundAt = null;
    _probingTag = null;
    _probingUntil = null;
    _lastProbeAt = null;
    _lastProbeError = '';
    _proxyConns = 0;
    _directConns = 0;
    _blockConns = 0;
    _rejectedConns = 0;
    _memAllocBytes = null;
    _lastActiveOutbound = null;
    _recentRoutes.clear();
    _recentDns.clear();
    _recentErrors.clear();
    _switchHistory.clear();
    _activityDebounce?.cancel();
    _activityDebounce = null;
  }

  @override
  Future<void> start(
    Map<String, dynamic> config, {
    required int readyPort,
    required int metricsPort,
    int? apiPort,
  }) async {
    if (_process != null) await stop();
    if (!File(paths.xrayBinary).existsSync()) {
      throw CoreStartException('Xray-core is not installed');
    }
    final meta = CoreConfigMeta.fromConfig(config);
    final useApi = apiPort != null && meta.hasBalancers;
    for (final port in {readyPort, metricsPort, if (useApi) apiPort}) {
      if (await _portInUse(port)) {
        throw CoreStartException(
          'Port $port is already in use — another proxy app may be running',
        );
      }
    }

    await paths.runDir.create(recursive: true);
    final cfg = File(paths.runConfig);
    await cfg.writeAsString(jsonEncode(config));
    if (!Platform.isWindows) await Process.run('chmod', ['600', cfg.path]);

    _recent.clear();
    _resetActivity(meta: meta);
    _apiPort = useApi ? apiPort : null;
    if (meta.hasObservatory) {
      // Xray runs an initial probe sweep immediately on startup.
      _probingUntil = DateTime.now().add(const Duration(seconds: 12));
    }
    _stopping = false;
    final p = await Process.start(
      paths.xrayBinary,
      ['run', '-c', cfg.path],
      environment: xrayProcessEnvironment(paths.coreDir.path),
      workingDirectory: paths.coreDir.path,
    );
    _process = p;
    await File(paths.pidFile).writeAsString('${p.pid}');
    p.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine);
    p.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine);

    var exited = false;
    int? exitCode;
    unawaited(
      p.exitCode.then((code) {
        exited = true;
        exitCode = code;
        if (identical(_process, p)) {
          _process = null;
          _statsTimer?.cancel();
          _balancerTimer?.cancel();
          _metricsClient?.close(force: true);
          _metricsClient = null;
          _apiPort = null;
          _resetActivity();
          if (!_activity.isClosed) _activity.add(CoreActivity.idle);
          if (!_stopping) {
            _emit(
              LogLevel.error,
              'core',
              'Xray-core exited unexpectedly (code $code)',
            );
            if (!_crashes.isClosed) _crashes.add(code);
          }
        }
        File(paths.pidFile).delete().ignore();
      }),
    );

    // Wait until the SOCKS inbound accepts connections.
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(deadline)) {
      if (exited) {
        final tail = _recent
            .where(
              (l) =>
                  l.contains('Failed') ||
                  l.contains('[Error]') ||
                  l.contains('failed'),
            )
            .toList();
        throw CoreStartException(
          tail.isNotEmpty
              ? _shorten(tail.last)
              : 'Xray-core exited with code $exitCode',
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
    _lastAt = null;
    _metricsClient?.close(force: true);
    _metricsClient = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 800)
      ..idleTimeout = const Duration(seconds: 15)
      ..findProxy = (_) => 'DIRECT';
    _emitActivityNow();
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_pollStats(metricsPort)),
    );
    unawaited(_pollStats(metricsPort));

    _balancerTimer?.cancel();
    if (useApi && _hasQueryableBalancers()) {
      unawaited(_pollBalancers());
      _balancerTimer = Timer.periodic(
        const Duration(seconds: 6),
        (_) => unawaited(_pollBalancers()),
      );
    }
  }

  static bool _supportsBalancerInfo(BalancerInfo b) {
    final s = b.strategy.toLowerCase();
    return s == 'leastping' ||
        s == 'leastload' ||
        (b.overrideTarget != null && b.overrideTarget!.isNotEmpty);
  }

  bool _hasQueryableBalancers() => _balancers.any(_supportsBalancerInfo);

  Future<String> _fetchMetricsVars(int metricsPort) async {
    final client = _metricsClient;
    if (client == null) throw StateError('Metrics client closed');
    final req = await client
        .getUrl(Uri.parse('http://127.0.0.1:$metricsPort/debug/vars'))
        .timeout(const Duration(milliseconds: 800));
    final res = await req.close().timeout(const Duration(milliseconds: 800));
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw HttpException('HTTP ${res.statusCode}');
    }
    return await res.transform(utf8.decoder).join().timeout(
      const Duration(milliseconds: 800),
    );
  }

  String _shorten(String line) {
    final m = RegExp(r'\] (.*)$').firstMatch(line);
    final s = m?.group(1) ?? line;
    return s.length > 240 ? '${s.substring(0, 240)}…' : s;
  }

  Future<bool> _portInUse(int port) async {
    try {
      final s = await Socket.connect(
        '127.0.0.1',
        port,
        timeout: const Duration(milliseconds: 300),
      );
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _pollStats(int metricsPort) async {
    if (_process == null) return;
    try {
      final body = await _fetchMetricsVars(metricsPort);
      final decoded = jsonDecode(body);
      if (decoded is! Map) return;
      final vars = decoded.cast<String, dynamic>();
      final now = DateTime.now();

      final stats = vars['stats'] as Map?;
      final inbound = (stats?['inbound'] as Map?) ?? const {};
      var up = 0, down = 0;
      for (final v in inbound.values) {
        if (v is Map) {
          up += (v['uplink'] as num?)?.toInt() ?? 0;
          down += (v['downlink'] as num?)?.toInt() ?? 0;
        }
      }
      if (_lastUp != null && _lastAt != null) {
        final dt = now.difference(_lastAt!).inMilliseconds / 1000;
        if (dt > 0 && !_traffic.isClosed) {
          _traffic.add(
            TrafficSample(
              ((down - _lastDown!).clamp(0, 1 << 62)) / dt,
              ((up - _lastUp!).clamp(0, 1 << 62)) / dt,
            ),
          );
        }
      }
      _lastUp = up;
      _lastDown = down;
      _lastAt = now;

      // Per-outbound traffic counters reveal which proxy outbound carries bytes.
      final outbound = (stats?['outbound'] as Map?) ?? const {};
      final dtOut = _lastOutAt == null
          ? 0.0
          : now.difference(_lastOutAt!).inMilliseconds / 1000;
      final nextTraffic = <String, OutboundTraffic>{};
      String? busiestProxy;
      var busiestBps = 0.0;
      for (final entry in outbound.entries) {
        final tag = entry.key.toString();
        final v = entry.value;
        if (v is! Map) continue;
        final oUp = (v['uplink'] as num?)?.toInt() ?? 0;
        final oDown = (v['downlink'] as num?)?.toInt() ?? 0;
        final prev = _lastOutBytes[tag];
        final upBps = prev != null && dtOut > 0
            ? ((oUp - prev.up).clamp(0, 1 << 62)) / dtOut
            : 0.0;
        final downBps = prev != null && dtOut > 0
            ? ((oDown - prev.down).clamp(0, 1 << 62)) / dtOut
            : 0.0;
        _lastOutBytes[tag] = (up: oUp, down: oDown);
        nextTraffic[tag] = OutboundTraffic(
          tag: tag,
          downBps: downBps,
          upBps: upBps,
          totalDown: oDown,
          totalUp: oUp,
        );
        if (!_meta.nonProxyTags.contains(tag)) {
          final bps = upBps + downBps;
          if (bps > busiestBps) {
            busiestBps = bps;
            busiestProxy = tag;
          }
        }
      }
      _lastOutAt = now;
      _outboundTraffic = nextTraffic;
      if (busiestProxy != null) {
        _lastProxyOutbound = busiestProxy;
        _lastProxyOutboundAt = now;
      }

      _memAllocBytes = parseDebugVarsMemAlloc(vars);

      // Observatory health & delay readings.
      final obs = parseDebugVarsObservatory(vars);
      if (obs.isNotEmpty) {
        _observations = obs;
        DateTime? latestTry;
        for (final o in obs.values) {
          final t = o.lastTryAt ?? o.lastSeenAt;
          if (t != null && (latestTry == null || t.isAfter(latestTry))) {
            latestTry = t;
          }
        }
        if (latestTry != null) {
          _lastProbeAt = latestTry;
        } else {
          _lastProbeAt ??= now;
        }
        // Clear the initial startup probing banner once all expected nodes (or
        // at least one alive node) have reported.
        if (_probingTag == null &&
            (obs.values.any((o) => o.alive) ||
                (_meta.expectedObservedTags.isNotEmpty &&
                    obs.length >= _meta.expectedObservedTags.length))) {
          _probingUntil = null;
        }
      }

      _emitActivityNow();
    } catch (_) {
      // metrics not ready yet
    }
  }

  Future<void> _pollBalancers() async {
    final port = _apiPort;
    if (port == null || _process == null || _pollingBalancers) return;
    if (_balancers.isEmpty) return;
    _pollingBalancers = true;
    try {
      final updated = <BalancerInfo>[];
      var changed = false;
      for (final b in _balancers) {
        if (_process == null || _apiPort != port) return;
        if (!_supportsBalancerInfo(b)) {
          updated.add(b);
          continue;
        }
        try {
          final res = await Process.run(
            paths.xrayBinary,
            ['api', 'bi', '--server=127.0.0.1:$port', b.tag],
            environment: xrayProcessEnvironment(paths.coreDir.path),
            workingDirectory: paths.coreDir.path,
          ).timeout(const Duration(seconds: 2));
          if (res.exitCode == 0) {
            final parsed = parseBalancerInfoJson(res.stdout.toString());
            if (parsed != null) {
              final next = b.copyWith(
                chosenTargets: parsed.targets,
                overrideTarget: parsed.overrideTarget,
                clearOverride: parsed.overrideTarget == null,
              );
              if (next.overrideTarget != b.overrideTarget ||
                  !listEquals(next.chosenTargets, b.chosenTargets)) {
                changed = true;
              }
              updated.add(next);
              continue;
            }
          }
        } catch (_) {
          // Transient API error; keep last known state.
        }
        updated.add(b);
      }
      if (_process != null && _apiPort == port) {
        _balancers = updated;
        if (changed) _emitActivityNow();
      }
    } finally {
      _pollingBalancers = false;
    }
  }

  @override
  Future<void> overrideBalancer(String balancerTag, String? targetTag) async {
    final port = _apiPort;
    if (port == null || _process == null) return;
    final args = [
      'api',
      'bo',
      '--server=127.0.0.1:$port',
      '-b',
      balancerTag,
      if (targetTag == null || targetTag.isEmpty) '-r' else targetTag,
    ];
    final res = await Process.run(
      paths.xrayBinary,
      args,
      environment: xrayProcessEnvironment(paths.coreDir.path),
      workingDirectory: paths.coreDir.path,
    ).timeout(const Duration(seconds: 3));
    if (res.exitCode != 0) {
      final err = res.stderr.toString().trim();
      throw CoreStartException(
        err.isNotEmpty ? err : 'Could not update balancer $balancerTag',
      );
    }
    _emit(
      LogLevel.info,
      'balancer',
      targetTag == null || targetTag.isEmpty
          ? '$balancerTag returned to automatic selection'
          : '$balancerTag pinned to $targetTag',
    );
    _balancers = [
      for (final b in _balancers)
        if (b.tag == balancerTag)
          b.copyWith(
            overrideTarget: targetTag,
            clearOverride: targetTag == null || targetTag.isEmpty,
          )
        else
          b,
    ];
    await _pollBalancers();
    _emitActivityNow();
  }

  void _scheduleActivityEmit() {
    if (_activityDebounce?.isActive == true) return;
    _activityDebounce = Timer(const Duration(milliseconds: 200), () {
      if (_process != null) _emitActivityNow();
    });
  }

  void _emitActivityNow() {
    _activityDebounce?.cancel();
    _activityDebounce = null;
    if (_process == null) return;
    final now = DateTime.now();
    var snapshot = buildCoreActivity(
      running: true,
      meta: _meta,
      balancers: _balancers,
      observations: _observations,
      outboundTraffic: _outboundTraffic,
      lastProxyOutbound: _lastProxyOutbound,
      lastProxyOutboundAt: _lastProxyOutboundAt,
      probingTag: _probingTag,
      probingUntil: _probingUntil,
      lastProbeAt: _lastProbeAt,
      lastProbeError: _lastProbeError,
      proxyConns: _proxyConns,
      directConns: _directConns,
      blockConns: _blockConns,
      rejectedConns: _rejectedConns,
      memAllocBytes: _memAllocBytes,
      recentRoutes: List<CoreRouteEvent>.unmodifiable(_recentRoutes),
      recentDns: List<CoreDnsEvent>.unmodifiable(_recentDns),
      recentErrors: List<CoreErrorEvent>.unmodifiable(_recentErrors),
      switchHistory: List<CoreSwitchEvent>.unmodifiable(_switchHistory),
      now: now,
    );

    final nextOut = snapshot.activeOutbound;
    if (nextOut != null && nextOut != _lastActiveOutbound) {
      final prev = _lastActiveOutbound;
      _lastActiveOutbound = nextOut;
      if (prev != null || snapshot.hasBalancers) {
        final isPinned = snapshot.balancers.any(
          (b) => b.overrideTarget == nextOut,
        );
        final reason = isPinned
            ? 'pinned'
            : snapshot.usingFallback
            ? 'fallback'
            : 'auto';
        _switchHistory.insert(
          0,
          CoreSwitchEvent(
            time: now,
            from: prev,
            to: nextOut,
            delayMs: snapshot.activeDelayMs,
            reason: reason,
          ),
        );
        if (_switchHistory.length > 30) _switchHistory.removeLast();
        snapshot = buildCoreActivity(
          running: true,
          meta: _meta,
          balancers: _balancers,
          observations: _observations,
          outboundTraffic: _outboundTraffic,
          lastProxyOutbound: _lastProxyOutbound,
          lastProxyOutboundAt: _lastProxyOutboundAt,
          probingTag: _probingTag,
          probingUntil: _probingUntil,
          lastProbeAt: _lastProbeAt,
          lastProbeError: _lastProbeError,
          proxyConns: _proxyConns,
          directConns: _directConns,
          blockConns: _blockConns,
          rejectedConns: _rejectedConns,
          memAllocBytes: _memAllocBytes,
          recentRoutes: List<CoreRouteEvent>.unmodifiable(_recentRoutes),
          recentDns: List<CoreDnsEvent>.unmodifiable(_recentDns),
          recentErrors: List<CoreErrorEvent>.unmodifiable(_recentErrors),
          switchHistory: List<CoreSwitchEvent>.unmodifiable(_switchHistory),
          now: now,
        );
      }
    }

    if (!_activity.isClosed) _activity.add(snapshot);
  }

  /// Resolves a complete [CoreActivity] snapshot from raw telemetry inputs.
  /// Shared between [XrayCore], [AndroidXrayCore], and unit tests.
  static CoreActivity buildCoreActivity({
    required bool running,
    required CoreConfigMeta meta,
    required List<BalancerInfo> balancers,
    required Map<String, OutboundObservation> observations,
    required Map<String, OutboundTraffic> outboundTraffic,
    String? lastProxyOutbound,
    DateTime? lastProxyOutboundAt,
    String? probingTag,
    DateTime? probingUntil,
    DateTime? lastProbeAt,
    String lastProbeError = '',
    int proxyConns = 0,
    int directConns = 0,
    int blockConns = 0,
    int rejectedConns = 0,
    int? memAllocBytes,
    List<CoreRouteEvent> recentRoutes = const [],
    List<CoreDnsEvent> recentDns = const [],
    List<CoreErrorEvent> recentErrors = const [],
    List<CoreSwitchEvent> switchHistory = const [],
    DateTime? now,
  }) {
    if (!running) return CoreActivity.idle;
    final clock = now ?? DateTime.now();

    // 1. Determine the balancer's own preferred target (walking loopback chains
    //    like `nobs-pool -> to-bs -> bs-pool` or `tier-0 -> lo-out-1 -> tier-1`).
    String? balancerPick;
    var balancerFallback = false;
    final fallbackTags = <String>{
      for (final b in balancers)
        if (b.fallbackTag != null && !meta.loopbackTags.contains(b.fallbackTag))
          b.fallbackTag!,
    };

    for (final b in balancers) {
      if (b.overrideTarget != null &&
          b.overrideTarget!.isNotEmpty &&
          !meta.nonProxyTags.contains(b.overrideTarget)) {
        balancerPick = b.overrideTarget;
        break;
      }
      final validChosen = b.chosenTargets
          .where((t) => !meta.nonProxyTags.contains(t))
          .toList();
      if (validChosen.isNotEmpty) {
        balancerPick = validChosen.first;
        break;
      }
      // For strategies like `random` (used by tiered burstObservatory configs),
      // `principle_target` can be empty; pick the fastest alive outbound
      // matching this balancer's selectors.
      OutboundObservation? bestMatch;
      for (final o in observations.values) {
        if (!o.alive || !b.matchesOutbound(o.tag)) continue;
        if (meta.nonProxyTags.contains(o.tag)) continue;
        if (bestMatch == null ||
            ((o.delayMs ?? 1 << 30) < (bestMatch.delayMs ?? 1 << 30))) {
          bestMatch = o;
        }
      }
      if (bestMatch != null) {
        balancerPick = bestMatch.tag;
        break;
      }
      // If fallback is a loopback, continue to the next tier; otherwise note it.
      if (b.fallbackTag != null && !meta.loopbackTags.contains(b.fallbackTag)) {
        balancerPick ??= b.fallbackTag;
        balancerFallback = true;
      }
    }

    // 2. Reconcile with live observed proxy traffic / access logs.
    String? activeOutbound;
    var fromTraffic = false;
    final recentTrafficFresh =
        lastProxyOutbound != null &&
        (lastProxyOutboundAt == null ||
            clock.difference(lastProxyOutboundAt) < const Duration(seconds: 45));

    if (recentTrafficFresh &&
        !meta.nonProxyTags.contains(lastProxyOutbound)) {
      activeOutbound = lastProxyOutbound;
      fromTraffic = true;
    } else if (balancerPick != null) {
      activeOutbound = balancerPick;
    } else if (lastProxyOutbound != null &&
        !meta.nonProxyTags.contains(lastProxyOutbound)) {
      activeOutbound = lastProxyOutbound;
      fromTraffic = true;
    } else if (meta.proxyTags.length == 1) {
      activeOutbound = meta.proxyTags.first;
    }

    // Detect if the active outbound is actually a fallback (e.g., `proxy` while
    // balancer selects `proxy-`).
    var usingFallback = balancerFallback;
    if (activeOutbound != null && balancers.isNotEmpty) {
      final matchedBySelector = balancers.any(
        (b) => b.matchesOutbound(activeOutbound!),
      );
      if (!matchedBySelector && fallbackTags.contains(activeOutbound)) {
        usingFallback = true;
      }
    }

    // 3. Determine observatory / probe state.
    final isProbingNow =
        probingTag != null ||
        (probingUntil != null && clock.isBefore(probingUntil));
    final alive = observations.values.where((o) => o.alive).length;
    final hasObs = meta.hasObservatory || observations.isNotEmpty;

    final CoreProbeState probeState;
    if (!hasObs) {
      probeState = CoreProbeState.none;
    } else if (isProbingNow && observations.isEmpty) {
      probeState = CoreProbeState.probing;
    } else if (observations.isNotEmpty && alive == 0) {
      probeState = CoreProbeState.error;
    } else if (isProbingNow) {
      probeState = CoreProbeState.probing;
    } else if (usingFallback) {
      probeState = CoreProbeState.degraded;
    } else if (alive > 0) {
      probeState = CoreProbeState.ready;
    } else {
      probeState = CoreProbeState.probing;
    }

    // 4. Concise 1-line note explaining what Xray is doing right now.
    String statusNote = '';
    if (probingTag != null) {
      statusNote = 'Pinging ${CoreActivity.compactTag(probingTag)}…';
    } else if (probeState == CoreProbeState.probing && observations.isEmpty) {
      final total = meta.expectedObservedTags.length;
      statusNote = total > 0
          ? 'Pinging $total balancer nodes…'
          : 'Pinging balancer nodes…';
    } else if (probeState == CoreProbeState.error) {
      statusNote = lastProbeError.isNotEmpty
          ? lastProbeError
          : 'No healthy balancer nodes';
    } else if (usingFallback && activeOutbound != null) {
      statusNote = 'Using fallback ${CoreActivity.compactTag(activeOutbound)}';
    } else if (recentRoutes.isNotEmpty) {
      final r = recentRoutes.first;
      statusNote = '${r.destination} → ${CoreActivity.compactTag(r.outbound)}';
    }

    return CoreActivity(
      running: true,
      meta: meta,
      probeState: probeState,
      balancers: balancers,
      observations: observations,
      outboundTraffic: outboundTraffic,
      activeOutbound: activeOutbound,
      activeOutboundFromTraffic: fromTraffic,
      usingFallback: usingFallback,
      probingTag: probingTag,
      lastProbeAt: lastProbeAt,
      lastProbeError: lastProbeError,
      proxyConns: proxyConns,
      directConns: directConns,
      blockConns: blockConns,
      rejectedConns: rejectedConns,
      memAllocBytes: memAllocBytes,
      recentRoutes: recentRoutes,
      recentDns: recentDns,
      recentErrors: recentErrors,
      switchHistory: switchHistory,
      statusNote: statusNote,
    );
  }

  static final _lineRe = RegExp(
    r'^\d{4}/\d\d/\d\d (\d\d:\d\d:\d\d(?:\.\d+)?) (?:\[(Debug|Info|Warning|Error)\] )?(?:\[\d+\] )?(.*)$',
  );
  static final _accessRouteRe = RegExp(
    r'^from \S+ accepted (tcp|udp):([^\s\[]+) \[([^\]]+?)\s*(?:->|>>)\s*([^\]]+)\]',
  );
  static final _accessRejectRe = RegExp(r'^from \S+ rejected\s+(.+)$');
  static final _burstCheckingRe = RegExp(r'^checking\s+(\S+)');
  static final _burstErrorRe = RegExp(
    r'^error ping \S+ with (\S+):\s*(.+)$',
  );

  void _recordError(String module, String message, {required bool isError}) {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return;
    final now = DateTime.now();
    if (_recentErrors.isNotEmpty) {
      final prev = _recentErrors.first;
      if (prev.module == module &&
          prev.message == trimmed &&
          now.difference(prev.time) < const Duration(seconds: 3)) {
        return;
      }
    }
    _recentErrors.insert(
      0,
      CoreErrorEvent(
        time: now,
        module: module,
        message: trimmed,
        isError: isError,
      ),
    );
    if (_recentErrors.length > 25) _recentErrors.removeLast();
    _scheduleActivityEmit();
  }

  void _recordDns(String msg) {
    final parsed = parseDnsLogLine(msg, DateTime.now());
    if (parsed == null) return;
    _recentDns.insert(0, parsed);
    if (_recentDns.length > 25) _recentDns.removeLast();
    _scheduleActivityEmit();
  }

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
    if (m.group(2) == null &&
        RegExp(r'^from \S+ (accepted|rejected) ').hasMatch(msg)) {
      _handleAccessLine(msg);
      _emit(LogLevel.info, 'access', msg, LogSource.access);
      return;
    }
    // DNS log without level: "UDP:8.8.8.8:53 got answer: …"
    if (m.group(2) == null && msg.contains(' got answer: ')) {
      _recordDns(msg);
      _emit(LogLevel.info, 'dns', msg, LogSource.dns);
      return;
    }

    var module = 'core';
    var fullModule = '';
    final mod = RegExp(r'^([a-z0-9_]+(?:/[a-z0-9_]+)*): ').firstMatch(msg);
    if (mod != null) {
      fullModule = mod.group(1)!;
      final parts = fullModule.split('/');
      module = parts.first == 'proxy' && parts.length > 1
          ? parts[1]
          : parts.last;
      msg = msg.substring(mod.end);
    }
    if (fullModule.startsWith('app/observatory')) {
      _handleObservatoryLog(msg);
    } else if (fullModule.startsWith('app/dns') && msg.contains(' got answer: ')) {
      _recordDns(msg);
    }
    if (level == LogLevel.warning || level == LogLevel.error) {
      _recordError(module, msg, isError: level == LogLevel.error);
    }
    final source =
        fullModule.startsWith('app/dns') ? LogSource.dns : LogSource.core;
    _emit(level, module, msg, source);
  }

  void _handleAccessLine(String msg) {
    final rejected = _accessRejectRe.firstMatch(msg);
    if (rejected != null) {
      _rejectedConns++;
      _recordError('access', 'rejected ${rejected.group(1)!}', isError: true);
      return;
    }
    final route = _accessRouteRe.firstMatch(msg);
    if (route == null) return;
    final protocol = route.group(1)!;
    final rawDest = route.group(2)!;
    final inbound = route.group(3)!.trim();
    final outbound = route.group(4)!.trim();
    if (outbound == 'api' || outbound == 'metrics') return;
    // Strip port for compact display (`google.com:443` -> `google.com`).
    final dest = rawDest.startsWith('[')
        ? rawDest
        : rawDest.replaceFirst(RegExp(r':\d+$'), '');

    final now = DateTime.now();
    if (outbound == 'direct' || outbound.contains('direct')) {
      _directConns++;
    } else if (outbound == 'block' || outbound.contains('block')) {
      _blockConns++;
    } else if (!_meta.nonProxyTags.contains(outbound)) {
      _proxyConns++;
      _lastProxyOutbound = outbound;
      _lastProxyOutboundAt = now;
    }

    _recentRoutes.insert(
      0,
      CoreRouteEvent(
        time: now,
        destination: dest,
        inbound: inbound,
        outbound: outbound,
        protocol: protocol,
      ),
    );
    if (_recentRoutes.length > 25) _recentRoutes.removeLast();
    _scheduleActivityEmit();
  }

  void _handleObservatoryLog(String msg) {
    final now = DateTime.now();
    if (msg.contains('perform one-time health check') ||
        msg.contains('observatory') && msg.contains('start')) {
      _probingUntil = now.add(const Duration(seconds: 6));
      _scheduleActivityEmit();
      return;
    }
    final checking = _burstCheckingRe.firstMatch(msg);
    if (checking != null) {
      _probingTag = checking.group(1);
      _probingUntil = now.add(const Duration(seconds: 4));
      _scheduleActivityEmit();
      return;
    }
    final err = _burstErrorRe.firstMatch(msg);
    if (err != null) {
      final tag = err.group(1)!;
      final detail = err.group(2)!.trim();
      _lastProbeError = '${CoreActivity.compactTag(tag)}: $detail';
      if (_probingTag == tag) _probingTag = null;
      _scheduleActivityEmit();
      return;
    }
    if (msg.contains('updated') || msg.contains('finished')) {
      _probingTag = null;
      _probingUntil = null;
      _lastProbeAt = now;
      _scheduleActivityEmit();
    }
  }

  @override
  Future<void> stop() async {
    final p = _process;
    _statsTimer?.cancel();
    _balancerTimer?.cancel();
    _activityDebounce?.cancel();
    _metricsClient?.close(force: true);
    _metricsClient = null;
    _apiPort = null;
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
    _resetActivity();
    if (!_activity.isClosed) _activity.add(CoreActivity.idle);
    _emit(LogLevel.info, 'core', 'Xray-core stopped (PID ${p.pid})');
  }

  @override
  void dispose() {
    _stopping = true;
    _statsTimer?.cancel();
    _balancerTimer?.cancel();
    _activityDebounce?.cancel();
    _metricsClient?.close(force: true);
    _metricsClient = null;
    if (!_traffic.isClosed) _traffic.close();
    if (!_activity.isClosed) _activity.close();
    if (!_logs.isClosed) _logs.close();
    if (!_crashes.isClosed) _crashes.close();
  }
}
