import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/log_entry.dart';
import '../models/server.dart';
import '../state/settings.dart';
import 'latency.dart';
import 'paths.dart';

/// Health states reported by [ConnectionWatchdog], matching Tuiray's states.
enum WatchdogState {
  off('Off'),
  idle('Idle'),
  ok('Watching'),
  degraded('Degraded'),
  down('Down'),
  noInternet('No internet'),
  switching('Switching…'),
  exhausted('No working config');

  const WatchdogState(this.label);
  final String label;
}

class WatchdogProbeResult {
  const WatchdogProbeResult.ok(this.ms) : ok = true, error = '';
  const WatchdogProbeResult.fail(this.error) : ok = false, ms = null;

  final bool ok;
  final int? ms;
  final String error;
}

class WatchdogSnapshot {
  const WatchdogSnapshot({
    this.state = WatchdogState.off,
    this.proxyOk,
    this.proxyMs,
    this.proxyError = '',
    this.internetOk,
    this.internetMs,
    this.internetError = '',
    this.failures = 0,
    this.checks = 0,
    this.switches = 0,
    this.lastCheck,
    this.lastSwitch,
    this.nextCheckAt,
    this.busy = false,
    this.paused = false,
    this.scanning = false,
    this.ready = 0,
    this.message = '',
  });

  final WatchdogState state;
  final bool? proxyOk;
  final int? proxyMs;
  final String proxyError;
  final bool? internetOk;
  final int? internetMs;
  final String internetError;
  final int failures;
  final int checks;
  final int switches;
  final DateTime? lastCheck;
  final DateTime? lastSwitch;
  final DateTime? nextCheckAt;
  final bool busy;
  final bool paused;

  /// A background check of the other servers is running.
  final bool scanning;

  /// Other servers verified recently enough to be switched to unchecked.
  final int ready;
  final String message;

  static const _sentinel = Object();

  WatchdogSnapshot copyWith({
    WatchdogState? state,
    Object? proxyOk = _sentinel,
    Object? proxyMs = _sentinel,
    String? proxyError,
    Object? internetOk = _sentinel,
    Object? internetMs = _sentinel,
    String? internetError,
    int? failures,
    int? checks,
    int? switches,
    Object? lastCheck = _sentinel,
    Object? lastSwitch = _sentinel,
    Object? nextCheckAt = _sentinel,
    bool? busy,
    bool? paused,
    bool? scanning,
    int? ready,
    String? message,
  }) => WatchdogSnapshot(
    state: state ?? this.state,
    proxyOk: identical(proxyOk, _sentinel) ? this.proxyOk : proxyOk as bool?,
    proxyMs: identical(proxyMs, _sentinel) ? this.proxyMs : proxyMs as int?,
    proxyError: proxyError ?? this.proxyError,
    internetOk: identical(internetOk, _sentinel)
        ? this.internetOk
        : internetOk as bool?,
    internetMs: identical(internetMs, _sentinel)
        ? this.internetMs
        : internetMs as int?,
    internetError: internetError ?? this.internetError,
    failures: failures ?? this.failures,
    checks: checks ?? this.checks,
    switches: switches ?? this.switches,
    lastCheck: identical(lastCheck, _sentinel)
        ? this.lastCheck
        : lastCheck as DateTime?,
    lastSwitch: identical(lastSwitch, _sentinel)
        ? this.lastSwitch
        : lastSwitch as DateTime?,
    nextCheckAt: identical(nextCheckAt, _sentinel)
        ? this.nextCheckAt
        : nextCheckAt as DateTime?,
    busy: busy ?? this.busy,
    paused: paused ?? this.paused,
    scanning: scanning ?? this.scanning,
    ready: ready ?? this.ready,
    message: message ?? this.message,
  );

  String nextCheckLabel(DateTime now, {required bool enabled}) {
    if (!enabled) return 'off';
    if (busy) return 'checking…';
    if (paused) return 'paused';
    final next = nextCheckAt;
    if (next == null) return 'scheduled';
    final diff = next.difference(now);
    final seconds = diff.isNegative ? 0 : diff.inSeconds;
    if (seconds < 60) return 'in ${seconds}s';
    final m = seconds ~/ 60;
    final s = (seconds % 60).toString().padLeft(2, '0');
    return 'in ${m}m ${s}s';
  }

  String summary({required bool enabled}) {
    if (!enabled) return 'Off';
    final parts = <String>[
      state == WatchdogState.idle ? 'Idle (disconnected)' : state.label,
    ];
    if (proxyOk == true && proxyMs != null) {
      parts.add('proxy $proxyMs ms');
    } else if (proxyOk == false) {
      parts.add('proxy down');
    }
    if (internetOk == false) {
      parts.add('no direct link');
    } else if (internetOk == true && internetMs != null) {
      parts.add('direct $internetMs ms');
    }
    if (ready > 0) parts.add('$ready ready');
    if (switches > 0) {
      parts.add('$switches switch${switches == 1 ? '' : 'es'}');
    }
    return parts.join(' · ');
  }
}

typedef WatchdogLogCallback = void Function(LogLevel level, String message);
typedef WatchdogCandidateProbe = Future<int> Function(
  Server server,
  Duration timeout,
  String url,
);

String _shortError(Object error) {
  final text = switch (error) {
    TimeoutException() => 'timed out',
    SocketException(:final message) when message.isNotEmpty => message,
    FormatException(:final message) when message.isNotEmpty => message,
    _ => '$error',
  }.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) return error.runtimeType.toString();
  return text.length > 120 ? '${text.substring(0, 120)}…' : text;
}

/// Periodic tunnel health monitor and automatic failover switcher,
/// modelled after Tuiray's Watchdog.
///
/// With the pre-check ("hot swap") on, it also tests the other servers in
/// the background while the tunnel is healthy, so that when the current
/// config dies it switches straight to one known to work instead of
/// probing each candidate first.
class ConnectionWatchdog extends ChangeNotifier {
  ConnectionWatchdog({
    required this.settings,
    required this.isConnected,
    required this.currentServer,
    required this.servers,
    required this.activateServer,
    required this.onLog,
    this.onNotify,
    this.paths,
    Future<WatchdogProbeResult> Function()? checkProxy,
    Future<WatchdogProbeResult> Function()? checkInternet,
    WatchdogCandidateProbe? probeCandidate,
    DateTime Function()? clock,
    this.isCoreProbing,
    this.settleDuration = const Duration(seconds: 6),
    this.settlePollInterval = const Duration(milliseconds: 500),
    this.maxActivationAttempts = 3,
    this.maxSwitchesPerWindow = 4,
    this.flapWindow = const Duration(minutes: 5),
  }) : _checkProxyOverride = checkProxy,
       _checkInternetOverride = checkInternet,
       _probeCandidateOverride = probeCandidate,
       _now = clock ?? DateTime.now;

  final SettingsStore settings;
  final bool Function() isConnected;
  final Server? Function() currentServer;
  final List<Server> Function() servers;
  final Future<bool> Function(String serverId) activateServer;
  final WatchdogLogCallback onLog;
  final void Function(String message)? onNotify;
  final AppPaths? paths;

  /// Optional callback reporting whether Xray's own internal observatory /
  /// balancer is currently probing or failing over, so Watchdog gives it a
  /// grace cycle instead of switching away prematurely.
  final bool Function()? isCoreProbing;
  final Future<WatchdogProbeResult> Function()? _checkProxyOverride;
  final Future<WatchdogProbeResult> Function()? _checkInternetOverride;
  final WatchdogCandidateProbe? _probeCandidateOverride;
  final DateTime Function() _now;
  final Duration settleDuration;
  final Duration settlePollInterval;

  /// Caps consecutive failed live `activateServer` attempts inside one switch
  /// pass so a systemic probe failure never thrashes through dozens of configs.
  final int maxActivationAttempts;

  /// Anti-flap circuit-breaker: after this many switches inside [flapWindow],
  /// auto-switching pauses until the window clears or the user intervenes.
  final int maxSwitchesPerWindow;
  final Duration flapWindow;

  WatchdogSnapshot _snapshot = const WatchdogSnapshot();
  WatchdogSnapshot get snapshot => _snapshot;

  bool get enabled => settings.watchdogEnabled;
  bool get paused => _pausedCount > 0;
  bool get busy => _busy;

  Timer? _timer;
  bool _started = false;
  bool _stopped = false;
  bool _busy = false;
  int _pausedCount = 0;
  int _generation = 0;
  DateTime? _dueAt;
  Duration? _pendingDelay;
  LatencyTester? _probeTester;

  /// Last successful pre-check of a server, by id.
  final _verified = <String, ({DateTime at, int ms})>{};
  DateTime? _lastScanAt;
  bool _scanning = false;

  /// Invalidated whenever the current server changes or a switch begins,
  /// so that a pre-check in flight stops recording results.
  int _scanGeneration = 0;

  final _good = <String, DateTime>{};
  final _bad = <String, DateTime>{};
  final _recentSwitches = <DateTime>[];

  void _emit(WatchdogSnapshot next) {
    _snapshot = next;
    if (!_stopped) notifyListeners();
  }

  /// Starts scheduling if watchdog is enabled in [settings].
  void start() {
    if (_started) return;
    _started = true;
    _stopped = false;
    if (enabled) {
      _emit(_snapshot.copyWith(state: WatchdogState.idle, message: ''));
      checkNow();
    }
  }

  /// Stops timers and terminates any in-flight candidate probes.
  Future<void> stop() async {
    _stopped = true;
    _generation++;
    _scanGeneration++;
    _timer?.cancel();
    _timer = null;
    _pendingDelay = null;
    final tester = _probeTester;
    _probeTester = null;
    if (tester != null) await tester.close();
  }

  /// Reflects an external change to [SettingsStore.watchdogEnabled].
  void syncEnabled() {
    if (_stopped) return;
    if (!enabled) {
      _generation++;
      _scanGeneration++;
      _timer?.cancel();
      _timer = null;
      _pendingDelay = null;
      _dueAt = null;
      final tester = _probeTester;
      _probeTester = null;
      if (tester != null) unawaited(tester.close());
      _emit(WatchdogSnapshot(paused: paused));
      onLog(LogLevel.info, 'watchdog disabled');
      return;
    }
    _emit(
      _snapshot.copyWith(
        state: WatchdogState.idle,
        failures: 0,
        message: '',
        paused: paused,
      ),
    );
    onLog(LogLevel.info, 'watchdog enabled');
    checkNow();
  }

  /// Reschedules if interval changed while idle/waiting.
  void onSettingsChanged({required bool wasEnabled}) {
    if (_stopped) return;
    if (wasEnabled != enabled) {
      syncEnabled();
      return;
    }
    if (enabled && !_busy && !paused && _dueAt != null) {
      final maxDue = _now().add(_interval);
      if (_dueAt!.isAfter(maxDue)) {
        _schedule(_interval);
      }
    }
  }

  /// Brings the next check forward to [delay] from now.
  void checkNow({Duration delay = Duration.zero}) {
    if (_stopped || !enabled) return;
    final clamped = delay.isNegative ? Duration.zero : delay;
    if (_busy) {
      _pendingDelay = clamped;
      return;
    }
    _schedule(clamped);
  }

  /// Connection was just started, stopped, or manually switched:
  /// abort any stale probe/switch, clear failure streak, and re-check shortly.
  void kicked({Duration delay = const Duration(seconds: 3)}) {
    if (_stopped) return;
    _generation++;
    _scanGeneration++;
    _recentSwitches.clear();
    final tester = _probeTester;
    _probeTester = null;
    if (tester != null) unawaited(tester.close());
    if (!enabled) return;
    _emit(_snapshot.copyWith(failures: 0));
    checkNow(delay: delay);
  }

  /// Suspends checks (e.g. while manual latency testing is running).
  void pause() {
    if (_stopped) return;
    _pausedCount++;
    _scanGeneration++;
    _timer?.cancel();
    _timer = null;
    if (_probeTester != null) {
      _generation++;
      final tester = _probeTester;
      _probeTester = null;
      unawaited(tester!.close());
    }
    _emit(_snapshot.copyWith(paused: true, nextCheckAt: null));
  }

  /// Resumes checks once every matching [pause] has been released.
  void resume() {
    if (_stopped) return;
    if (_pausedCount == 0) return;
    _pausedCount--;
    if (_pausedCount > 0) return;
    _emit(_snapshot.copyWith(paused: false));
    if (!enabled || _busy) return;
    final due = _dueAt;
    if (due == null) {
      _schedule(Duration.zero);
    } else {
      final remaining = due.difference(_now());
      _schedule(remaining.isNegative ? Duration.zero : remaining);
    }
  }

  Duration get _interval =>
      Duration(seconds: settings.watchdogIntervalSeconds.clamp(5, 3600));

  Duration get _timeout =>
      Duration(seconds: settings.watchdogTimeoutSeconds.clamp(1, 60));

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = null;
    if (_stopped || !enabled) {
      _dueAt = null;
      return;
    }
    _dueAt = _now().add(delay);
    if (paused) {
      _emit(_snapshot.copyWith(paused: true, nextCheckAt: null));
      return;
    }
    _emit(_snapshot.copyWith(nextCheckAt: _dueAt, paused: false));
    _timer = Timer(delay, () => unawaited(runCycle()));
  }

  bool _aborted(int gen) =>
      _stopped || !enabled || paused || gen != _generation;

  /// Runs one health check cycle immediately. Exposed for deterministic testing.
  @visibleForTesting
  Future<void> runCycle() async {
    if (_stopped || !enabled || paused || _busy) return;
    _timer?.cancel();
    _timer = null;
    _busy = true;
    final gen = _generation;
    _emit(_snapshot.copyWith(busy: true, nextCheckAt: null));
    try {
      await _cycle(gen);
    } catch (error) {
      if (!_aborted(gen)) {
        final msg = _shortError(error);
        onLog(LogLevel.error, 'watchdog error: $msg');
        _emit(_snapshot.copyWith(message: msg));
      }
    } finally {
      _busy = false;
      if (!_stopped) {
        _emit(_snapshot.copyWith(busy: false));
        if (enabled && !paused) {
          final nextDelay = _pendingDelay ?? _interval;
          _pendingDelay = null;
          _schedule(nextDelay);
        } else {
          _pendingDelay = null;
        }
        _maybeScan();
      }
    }
  }

  Duration get _hotInterval => Duration(
    seconds: settings.watchdogHotSwapIntervalSeconds.clamp(60, 86400),
  );

  bool _scanAborted(int gen) =>
      _stopped ||
      !enabled ||
      paused ||
      !settings.watchdogHotSwap ||
      gen != _scanGeneration;

  /// Starts a pre-check pass when one is due: after a healthy check, and
  /// not more often than the pre-check interval.
  void _maybeScan() {
    if (_busy || _scanning || !settings.watchdogHotSwap || !isConnected()) {
      return;
    }
    if (_snapshot.state != WatchdogState.ok) return;
    final last = _lastScanAt;
    if (last != null && _now().difference(last) < _hotInterval) return;
    unawaited(runScan());
  }

  /// Tests the other servers, each in its own throwaway core, and remembers
  /// which ones answered. A later switch goes to one of them directly.
  @visibleForTesting
  Future<void> runScan() async {
    if (_scanAborted(_scanGeneration) || _scanning) return;
    if (!isConnected()) return;
    final list = candidates();
    final limit = settings.watchdogCandidates.clamp(0, 1000);
    if (limit > 0 && list.length > limit) {
      list.removeRange(limit, list.length);
    }

    _scanning = true;
    _lastScanAt = _now();
    final gen = _scanGeneration;
    final watch = Stopwatch()..start();
    _emit(_snapshot.copyWith(scanning: true));
    var answered = 0;
    try {
      // Without a direct link nothing can be learnt: every probe would fail
      // and the whole standby list would be written off.
      if (settings.watchdogCheckInternet) {
        final direct = await checkInternet();
        if (_scanAborted(gen)) return;
        if (!direct.ok) {
          onLog(LogLevel.info, 'no direct link, pre-check skipped');
          return;
        }
      }
      final tester = _newTester();
      if (tester == null && _probeCandidateOverride == null) return;
      if (tester != null) _probeTester = tester;
      try {
        await runPool<void>([
          for (final candidate in list)
            () async {
              if (_scanAborted(gen)) return;
              try {
                final ms = await _probeWith(candidate, tester);
                if (_scanAborted(gen)) return;
                _verified[candidate.id] = (at: _now(), ms: ms);
                _good[candidate.id] = _now();
                _bad.remove(candidate.id);
                answered++;
              } catch (_) {
                if (_scanAborted(gen)) return;
                _bad[candidate.id] = _now();
                _good.remove(candidate.id);
                _verified.remove(candidate.id);
              }
            },
        ], concurrency: settings.pingConcurrency.clamp(1, 32));
      } finally {
        if (identical(_probeTester, tester)) _probeTester = null;
        await tester?.close();
      }
    } finally {
      _scanning = false;
      if (!_stopped) {
        _emit(_snapshot.copyWith(scanning: false, ready: _hotCount()));
      }
    }
    if (_scanAborted(gen)) return;
    onLog(
      LogLevel.info,
      'pre-checked ${list.length} other server${list.length == 1 ? '' : 's'}: '
      '$answered answered in ${watch.elapsed.inSeconds}s',
    );
  }

  /// A pre-check counts as long as it is younger than two pre-check
  /// intervals; older ones are probed again at switch time.
  bool _isHot(String id) {
    if (!settings.watchdogHotSwap) return false;
    final verified = _verified[id];
    return verified != null &&
        _now().difference(verified.at) <= _hotInterval * 2;
  }

  int _hotCount() => candidates().where((s) => _isHot(s.id)).length;

  /// Stops a pre-check in flight without disturbing the health cycle.
  Future<void> _stopScan() async {
    _scanGeneration++;
    final tester = _probeTester;
    _probeTester = null;
    if (tester != null) await tester.close();
  }

  Future<WatchdogProbeResult> checkProxy() async {
    if (_checkProxyOverride != null) return _checkProxyOverride();
    try {
      final ms = await socksPing(
        settings.socksPort,
        timeout: _timeout,
        url: settings.watchdogProxyUrl,
        attempts: 2,
      );
      return WatchdogProbeResult.ok(ms);
    } catch (error) {
      return WatchdogProbeResult.fail(_shortError(error));
    }
  }

  Future<WatchdogProbeResult> checkInternet() async {
    if (_checkInternetOverride != null) return _checkInternetOverride();
    try {
      final ms = await directPing(
        settings.watchdogInternetUrl,
        timeout: _timeout,
      );
      return WatchdogProbeResult.ok(ms);
    } catch (error) {
      return WatchdogProbeResult.fail(_shortError(error));
    }
  }

  Future<void> _cycle(int gen) async {
    if (!isConnected()) {
      _emit(
        _snapshot.copyWith(
          state: WatchdogState.idle,
          proxyOk: null,
          proxyMs: null,
          proxyError: '',
          internetOk: null,
          internetMs: null,
          internetError: '',
          failures: 0,
          message: 'Xray is not running',
        ),
      );
      return;
    }

    final checkDirect = settings.watchdogCheckInternet;
    late final WatchdogProbeResult proxy;
    WatchdogProbeResult? internet;
    if (checkDirect) {
      final results = await Future.wait([checkProxy(), checkInternet()]);
      proxy = results[0];
      internet = results[1];
    } else {
      proxy = await checkProxy();
    }
    if (_aborted(gen)) return;

    if (!proxy.ok &&
        _snapshot.failures == 0 &&
        (isCoreProbing?.call() ?? false)) {
      onLog(
        LogLevel.info,
        'proxy check failed while Xray balancer is probing — giving it one cycle',
      );
      _emit(
        _snapshot.copyWith(
          proxyOk: false,
          proxyMs: null,
          proxyError: proxy.error,
          internetOk: internet?.ok,
          internetMs: internet?.ms,
          internetError: internet?.error ?? '',
          checks: _snapshot.checks + 1,
          lastCheck: _now(),
          message: 'Waiting for balancer probe…',
        ),
      );
      return;
    }

    final failures = proxy.ok ? 0 : _snapshot.failures + 1;
    _emit(
      _snapshot.copyWith(
        proxyOk: proxy.ok,
        proxyMs: proxy.ms,
        proxyError: proxy.error,
        internetOk: internet?.ok,
        internetMs: internet?.ms,
        internetError: internet?.error ?? '',
        failures: failures,
        checks: _snapshot.checks + 1,
        lastCheck: _now(),
      ),
    );

    if (proxy.ok) {
      final current = currentServer();
      if (current != null) {
        _good[current.id] = _now();
        _bad.remove(current.id);
      }
      _emit(_snapshot.copyWith(state: WatchdogState.ok, message: ''));
      return;
    }

    final threshold = settings.watchdogFailures.clamp(1, 20);
    onLog(
      LogLevel.warning,
      'proxy check failed (${proxy.error}) [$failures/$threshold]',
    );
    if (failures < threshold) {
      _emit(
        _snapshot.copyWith(state: WatchdogState.degraded, message: proxy.error),
      );
      return;
    }

    if (settings.watchdogRequireInternet &&
        checkDirect &&
        internet?.ok == false) {
      _emit(
        _snapshot.copyWith(
          state: WatchdogState.noInternet,
          message: 'No direct link either, leaving the config alone',
        ),
      );
      onLog(
        LogLevel.info,
        'no internet without the proxy either — not switching',
      );
      return;
    }

    if (!settings.watchdogAutoSwitch) {
      _emit(
        _snapshot.copyWith(state: WatchdogState.down, message: proxy.error),
      );
      return;
    }

    final cooldown = Duration(
      seconds: settings.watchdogCooldownSeconds.clamp(0, 3600),
    );
    final lastSwitch = _snapshot.lastSwitch;
    if (lastSwitch != null) {
      final since = _now().difference(lastSwitch);
      if (since < cooldown) {
        final secs = since.isNegative ? 0 : since.inSeconds;
        _emit(
          _snapshot.copyWith(
            state: WatchdogState.down,
            message: 'Switched ${secs}s ago, waiting out the cooldown',
          ),
        );
        return;
      }
    }

    final now = _now();
    _recentSwitches.removeWhere((t) => now.difference(t) >= flapWindow);
    if (maxSwitchesPerWindow > 0 &&
        _recentSwitches.length >= maxSwitchesPerWindow) {
      _emit(
        _snapshot.copyWith(
          state: WatchdogState.down,
          message:
              'Switched ${_recentSwitches.length} times recently — pausing auto-switch',
        ),
      );
      onLog(
        LogLevel.warning,
        'anti-flap guard: ${_recentSwitches.length} switches in ${flapWindow.inMinutes}m — holding current config',
      );
      return;
    }

    await _switch(gen);
  }

  /// Candidate servers ordered best-bet first:
  /// 1. Proven working by watchdog: those verified by a recent pre-check
  ///    (fastest first), then the rest by how recently they answered
  /// 2. Untried by watchdog (preferring fastest known latency, then untested, then failed-ping)
  /// 3. Previously failed by watchdog (failed longest ago first)
  List<Server> candidates() {
    final currentId = currentServer()?.id;
    final list = servers().where((s) => s.id != currentId).toList();
    final indexed = list.indexed.toList();
    indexed.sort((a, b) {
      final cmp = _compareCandidates(a.$2, b.$2);
      return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  int _compareCandidates(Server a, Server b) {
    final tierA = _tier(a);
    final tierB = _tier(b);
    if (tierA != tierB) return tierA.compareTo(tierB);
    if (tierA == 0) {
      final hotA = _isHot(a.id), hotB = _isHot(b.id);
      if (hotA != hotB) return hotA ? -1 : 1;
      if (hotA) return _verified[a.id]!.ms.compareTo(_verified[b.id]!.ms);
      // Answered most recently first.
      return _good[b.id]!.compareTo(_good[a.id]!);
    }
    if (tierA == 2) {
      // Failed longest ago first.
      return _bad[a.id]!.compareTo(_bad[b.id]!);
    }
    // Untried by watchdog: prefer known working latency fastest-first.
    final pingA = a.pingFailed ? null : a.pingMs;
    final pingB = b.pingFailed ? null : b.pingMs;
    if (pingA != null && pingB != null) return pingA.compareTo(pingB);
    if (pingA != null) return -1;
    if (pingB != null) return 1;
    if (a.pingFailed != b.pingFailed) return a.pingFailed ? 1 : -1;
    return 0;
  }

  int _tier(Server server) {
    if (_good.containsKey(server.id)) return 0;
    if (_bad.containsKey(server.id)) return 2;
    return 1;
  }

  /// A throwaway core for probes, or null when there is none to run.
  LatencyTester? _newTester() {
    final probePaths = paths;
    if (probePaths == null || !File(probePaths.xrayBinary).existsSync()) {
      return null;
    }
    return LatencyTester(
      timeout: _timeout,
      attempts: 1,
      url: settings.watchdogProxyUrl,
    );
  }

  /// Times one request through [candidate] in its own core.
  Future<int> _probeWith(Server candidate, LatencyTester? tester) {
    final override = _probeCandidateOverride;
    if (override != null) {
      return override(candidate, _timeout, settings.watchdogProxyUrl);
    }
    return tester!.probe(candidate, paths!);
  }

  Future<int> _probeOne(Server candidate) async {
    final tester = _newTester();
    if (tester == null && _probeCandidateOverride == null) {
      throw StateError('Xray-core is not installed');
    }
    if (tester != null) _probeTester = tester;
    try {
      return await _probeWith(candidate, tester);
    } finally {
      if (identical(_probeTester, tester)) _probeTester = null;
      await tester?.close();
    }
  }

  Future<void> _switch(int gen) async {
    // A pre-check in flight runs cores of its own; stop it before switching.
    await _stopScan();
    _scanning = false;
    if (_aborted(gen)) return;
    final original = currentServer();
    var list = candidates();
    if (list.isEmpty) {
      _emit(
        _snapshot.copyWith(
          state: WatchdogState.exhausted,
          message: 'No other server available',
        ),
      );
      onLog(LogLevel.warning, 'nothing to switch to');
      return;
    }

    final limit = settings.watchdogCandidates.clamp(0, 1000);
    if (limit > 0 && list.length > limit) {
      list = list.sublist(0, limit);
    }

    if (original != null) {
      _bad[original.id] = _now();
      _good.remove(original.id);
      _verified.remove(original.id);
    }

    _emit(
      _snapshot.copyWith(
        state: WatchdogState.switching,
        message: 'Trying ${list.length} server${list.length == 1 ? '' : 's'}',
      ),
    );
    onLog(
      LogLevel.warning,
      'proxy is dead, trying ${list.length} other server(s)',
    );

    var switched = false;
    var failedActivations = 0;
    try {
      for (final candidate in list) {
        if (_aborted(gen)) return;
        if (maxActivationAttempts > 0 &&
            failedActivations >= maxActivationAttempts) {
          onLog(
            LogLevel.warning,
            'stopping switch pass after $failedActivations failed live activations',
          );
          break;
        }
        // Verified by a recent pre-check: no need to probe it again, the
        // tunnel itself is checked once it is up.
        final verified = _isHot(candidate.id) ? _verified[candidate.id] : null;
        if (verified == null) {
          int ms;
          try {
            ms = await _probeOne(candidate);
          } catch (error) {
            if (_aborted(gen)) return;
            _bad[candidate.id] = _now();
            _good.remove(candidate.id);
            onLog(
              LogLevel.warning,
              '${candidate.shortName} failed (${_shortError(error)})',
            );
            continue;
          }
          if (_aborted(gen)) return;
          onLog(
            LogLevel.info,
            '${candidate.shortName} answered in $ms ms — switching',
          );
        } else {
          final ago = _now().difference(verified.at).inSeconds;
          onLog(
            LogLevel.info,
            '${candidate.shortName} verified ${ago}s ago '
            '(${verified.ms} ms) — switching',
          );
        }
        if (await _activate(candidate, gen)) {
          switched = true;
          final now = _now();
          _good[candidate.id] = now;
          _bad.remove(candidate.id);
          _recentSwitches.add(now);
          _emit(
            _snapshot.copyWith(
              state: WatchdogState.ok,
              failures: 0,
              lastSwitch: now,
              switches: _snapshot.switches + 1,
              ready: _hotCount(),
              message: 'Switched to ${candidate.shortName}',
            ),
          );
          onNotify?.call('Watchdog switched to ${candidate.shortName}');
          return;
        }
        if (_aborted(gen)) return;
        failedActivations++;
        _bad[candidate.id] = _now();
        _good.remove(candidate.id);
        _verified.remove(candidate.id);
      }
    } finally {
      final tester = _probeTester;
      _probeTester = null;
      if (tester != null) await tester.close();
    }

    if (_aborted(gen)) return;
    if (!switched) {
      if (original != null && currentServer()?.id != original.id) {
        onLog(LogLevel.info, 'bringing ${original.shortName} back up');
        await activateServer(original.id);
        if (_aborted(gen)) return;
      }
      _emit(
        _snapshot.copyWith(
          state: WatchdogState.exhausted,
          failures: 0,
          lastSwitch: _now(),
          message: 'No other server answered',
        ),
      );
      onLog(LogLevel.warning, 'none of the servers answered');
    }
  }

  Future<bool> _activate(Server candidate, int gen) async {
    final started = await activateServer(candidate.id);
    if (!started || _aborted(gen)) return false;

    final watch = Stopwatch()..start();
    var probeAttempts = 0;
    while (true) {
      if (_aborted(gen)) return false;
      if (isConnected()) {
        probeAttempts++;
        final result = await checkProxy();
        if (_aborted(gen)) return false;
        if (result.ok) {
          _emit(
            _snapshot.copyWith(
              proxyOk: true,
              proxyMs: result.ms,
              proxyError: '',
            ),
          );
          return true;
        }
      }
      final probing = isCoreProbing?.call() ?? false;
      final limit = probing ? settleDuration * 2 : settleDuration;
      if (watch.elapsed >= limit && (probeAttempts >= 2 || !isConnected())) {
        break;
      }
      await Future<void>.delayed(settlePollInterval);
    }

    onLog(
      LogLevel.warning,
      '${candidate.shortName} started but did not answer, moving on',
    );
    return false;
  }

  @override
  void dispose() {
    unawaited(stop());
    super.dispose();
  }
}
