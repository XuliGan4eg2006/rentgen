import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../models/core_activity.dart';
import '../models/log_entry.dart';
import '../models/server.dart';
import 'config_builder.dart';
import 'latency.dart';
import 'proxy_core.dart';

/// Result of one item returned by `libXray`'s in-process `pingBatch` method.
class AndroidPingResult {
  const AndroidPingResult({
    required this.ok,
    this.delayMs,
    this.error = '',
  });

  final bool ok;
  final int? delayMs;
  final String error;
}

/// An installed Android application available for per-app split tunneling.
class InstalledApp {
  const InstalledApp({
    required this.packageName,
    required this.label,
    this.isSystem = false,
    this.hasLauncher = true,
  });

  final String packageName;
  final String label;
  final bool isSystem;
  final bool hasLauncher;

  static InstalledApp? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final pkg = raw['packageName']?.toString().trim() ?? '';
    if (pkg.isEmpty) return null;
    final label = raw['label']?.toString().trim() ?? '';
    return InstalledApp(
      packageName: pkg,
      label: label.isEmpty ? pkg : label,
      isSystem: raw['isSystem'] == true,
      hasLauncher: raw['hasLauncher'] != false,
    );
  }
}

/// [ProxyCore] backed by an embedded mobile `libXray` VPN bridge over a
/// Flutter [MethodChannel] (`rentgen/android_vpn` on Android, `rentgen/ios_vpn`
/// on iOS via [IosXrayCore]).
class AndroidXrayCore implements ProxyCore {
  AndroidXrayCore({
    MethodChannel? channel,
    this.platformLabel = 'Android',
    this.tunName = 'tun0',
  }) : _channel = channel ?? const MethodChannel('rentgen/android_vpn');

  final MethodChannel _channel;
  final String platformLabel;
  final String tunName;

  bool _running = false;
  bool _stopping = false;
  Timer? _pollTimer;
  HttpClient? _metricsClient;
  int? _metricsPort;
  int? _lastUp, _lastDown;
  DateTime? _lastAt;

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

  @override
  Stream<TrafficSample> get traffic => _traffic.stream;
  @override
  Stream<CoreActivity> get activity => _activity.stream;
  @override
  Stream<LogEntry> get logs => _logs.stream;
  @override
  Stream<int> get crashes => _crashes.stream;
  @override
  int? get pid => null;
  @override
  bool get isRunning => _running;

  void _emitLog(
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
  }

  /// Returns Android 12+ Material You Monet tonal palette ARGB colors, or
  /// null on older Android versions or non-Android hosts.
  Future<Map<String, int>?> dynamicColors() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'dynamicColors',
      );
      if (raw == null || raw.isEmpty) return null;
      return {
        for (final entry in raw.entries)
          if (entry.value is num) entry.key: (entry.value as num).toInt(),
      };
    } catch (_) {
      return null;
    }
  }

  /// Queries the embedded `libXray` Xray-core version string.
  Future<String?> xrayVersion() async {
    try {
      final v = await _channel.invokeMethod<String>('xrayVersion');
      if (v == null || v.trim().isEmpty) return null;
      return v.trim();
    } catch (_) {
      return null;
    }
  }

  /// Returns true if the Android VPN service is currently running (e.g. when
  /// the Flutter UI restarts while the foreground VPN service stayed active).
  Future<bool> isActiveOnSystem() async {
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>('status');
      return status?['running'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Lists installed Android apps for per-app VPN split tunneling.
  Future<List<InstalledApp>> installedApps() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>('installedApps');
      if (raw == null) return const [];
      return raw.map(InstalledApp.fromMap).whereType<InstalledApp>().toList();
    } catch (_) {
      return const [];
    }
  }

  /// Pushes current VPN status, selected server, sorted server list, and
  /// optional pre-built runnable TUN configs to Android home-screen widgets.
  Future<void> syncWidgetState({
    required String status,
    required String selectedId,
    required String selectedName,
    required String selectedCountry,
    required String selectedStack,
    int? selectedPingMs,
    String exitIp = '',
    String coreSummary = '',
    String? serversJson,
    Map<String, String>? configs,
    String? splitTunnelMode,
    List<String>? splitTunnelApps,
  }) async {
    try {
      await _channel.invokeMethod<void>('syncWidgetState', {
        'status': status,
        'selectedId': selectedId,
        'selectedName': selectedName,
        'selectedCountry': selectedCountry,
        'selectedStack': selectedStack,
        'selectedPingMs': selectedPingMs,
        'exitIp': exitIp,
        'coreSummary': coreSummary,
        'serversJson': ?serversJson,
        'configs': ?configs,
        'splitTunnelMode': ?splitTunnelMode,
        'splitTunnelApps': ?splitTunnelApps,
      });
    } catch (_) {
      // Widget sync is best-effort (no-op in unit tests without native host).
    }
  }

  /// Consumes any pending selection or connect action triggered from an
  /// Android home-screen widget while the Flutter UI was backgrounded.
  Future<({String? selectedId, String? action})> consumeWidgetEvent() async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'consumeWidgetEvent',
      );
      final sel = res?['selectedId']?.toString();
      final act = res?['action']?.toString();
      return (
        selectedId: (sel != null && sel.isNotEmpty) ? sel : null,
        action: (act != null && act.isNotEmpty) ? act : null,
      );
    } catch (_) {
      return (selectedId: null, action: null);
    }
  }

  /// Reattaches telemetry polling to an already-running Android VPN service.
  void attachRunning({required int metricsPort}) {
    _running = true;
    _stopping = false;
    _metricsPort = metricsPort;
    _startPolling(metricsPort);
  }

  @override
  Future<void> start(
    Map<String, dynamic> config, {
    required int readyPort,
    required int metricsPort,
    int? apiPort,
    String serverName = 'Rentgen',
    String? splitTunnelMode,
    List<String>? splitTunnelApps,
  }) async {
    if (_running) await stop();
    final copy = (jsonDecode(jsonEncode(config)) as Map).cast<String, dynamic>();
    normalizeXrayConfig(copy);
    final inbounds = ((copy['inbounds'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .where((m) => m['protocol'] != 'tun')
        .toList();
    inbounds.insert(0, {
      'tag': 'tun',
      'protocol': 'tun',
      'settings': {'name': tunName, 'mtu': 1500},
      'sniffing': {
        'enabled': true,
        'destOverride': ['http', 'tls', 'quic'],
        'routeOnly': false,
      },
    });
    copy['inbounds'] = inbounds;

    final meta = CoreConfigMeta.fromConfig(copy);
    _resetActivity(meta: meta);
    if (meta.hasObservatory) {
      _probingUntil = DateTime.now().add(const Duration(seconds: 12));
    }
    _stopping = false;

    try {
      await _channel.invokeMethod<void>('start', {
        'config': jsonEncode(copy),
        'serverName': serverName,
        'splitTunnelMode': ?splitTunnelMode,
        'splitTunnelApps': ?splitTunnelApps,
      });
    } on PlatformException catch (e) {
      throw CoreStartException(e.message ?? 'Android VPN failed to start');
    }

    _running = true;
    _metricsPort = metricsPort;
    _lastUp = _lastDown = null;
    _lastAt = null;
    _emitActivityNow();
    _startPolling(metricsPort);
  }

  void _startPolling(int metricsPort) {
    _metricsClient?.close(force: true);
    _metricsClient = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 800)
      ..idleTimeout = const Duration(seconds: 15)
      ..findProxy = (_) => 'DIRECT';
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_pollTick(metricsPort)),
    );
    unawaited(_pollTick(metricsPort));
  }

  Future<void> _pollTick(int metricsPort) async {
    if (!_running || _stopping) return;
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>('status');
      if (status != null &&
          status['running'] != true &&
          status['starting'] != true) {
        final err = status['error']?.toString();
        _running = false;
        _pollTimer?.cancel();
        _metricsClient?.close(force: true);
        _metricsClient = null;
        _resetActivity();
        if (!_activity.isClosed) _activity.add(CoreActivity.idle);
        if (!_stopping) {
          if (err != null && err.isNotEmpty) {
            _emitLog(LogLevel.error, 'vpn', err);
          } else {
            _emitLog(LogLevel.info, 'vpn', 'Android VPN disconnected');
          }
          if (!_crashes.isClosed) _crashes.add(err == null ? 0 : 1);
        }
        return;
      }
    } catch (_) {}

    await _pollLogs();
    await _pollMetrics(metricsPort);
  }

  Future<void> _pollLogs() async {
    try {
      final text = await _channel.invokeMethod<String>('logs');
      if (text == null || text.isEmpty) return;
      for (final line in const LineSplitter().convert(text)) {
        _onLine(line);
      }
    } catch (_) {}
  }

  Future<void> _pollMetrics(int metricsPort) async {
    final client = _metricsClient;
    if (client == null || !_running) return;
    try {
      final req = await client
          .getUrl(Uri.parse('http://127.0.0.1:$metricsPort/debug/vars'))
          .timeout(const Duration(milliseconds: 800));
      final res = await req.close().timeout(const Duration(milliseconds: 800));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return;
      }
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(milliseconds: 800));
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
        _lastProbeAt = latestTry ?? _lastProbeAt ?? now;
        if (_probingTag == null &&
            (obs.values.any((o) => o.alive) ||
                (_meta.expectedObservedTags.isNotEmpty &&
                    obs.length >= _meta.expectedObservedTags.length))) {
          _probingUntil = null;
        }
      }

      _emitActivityNow();
    } catch (_) {
      // Metrics endpoint may not be ready immediately after tunnel start.
    }
  }

  void _emitActivityNow() {
    if (!_running) return;
    final now = DateTime.now();
    var snapshot = XrayCore.buildCoreActivity(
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
        _switchHistory.insert(
          0,
          CoreSwitchEvent(
            time: now,
            from: prev,
            to: nextOut,
            delayMs: snapshot.activeDelayMs,
            reason: snapshot.usingFallback ? 'fallback' : 'auto',
          ),
        );
        if (_switchHistory.length > 30) _switchHistory.removeLast();
        snapshot = XrayCore.buildCoreActivity(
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

  static final _lineRe = RegExp(
    r'^\d{4}/\d\d/\d\d (\d\d:\d\d:\d\d(?:\.\d+)?) (?:\[(Debug|Info|Warning|Error)\] )?(?:\[\d+\] )?(.*)$',
  );
  static final _accessRouteRe = RegExp(
    r'^from \S+ accepted (tcp|udp):([^\s\[]+) \[([^\]]+?)\s*(?:->|>>)\s*([^\]]+)\]',
  );
  static final _accessRejectRe = RegExp(r'^from \S+ rejected\s+(.+)$');
  static final _burstCheckingRe = RegExp(r'^checking\s+(\S+)');
  static final _burstErrorRe = RegExp(r'^error ping \S+ with (\S+):\s*(.+)$');

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    final m = _lineRe.firstMatch(line);
    if (m == null) {
      _emitLog(LogLevel.info, 'core', line.trim());
      return;
    }
    final level = switch (m.group(2)) {
      'Debug' => LogLevel.debug,
      'Warning' => LogLevel.warning,
      'Error' => LogLevel.error,
      _ => LogLevel.info,
    };
    var msg = m.group(3)!;

    if (m.group(2) == null &&
        RegExp(r'^from \S+ (accepted|rejected) ').hasMatch(msg)) {
      final rejected = _accessRejectRe.firstMatch(msg);
      if (rejected != null) {
        _rejectedConns++;
        _recordError('access', 'rejected ${rejected.group(1)!}', isError: true);
      } else {
        final route = _accessRouteRe.firstMatch(msg);
        if (route != null) {
          final protocol = route.group(1)!;
          final rawDest = route.group(2)!;
          final inbound = route.group(3)!.trim();
          final outbound = route.group(4)!.trim();
          if (outbound != 'api' && outbound != 'metrics') {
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
          }
        }
      }
      _emitLog(LogLevel.info, 'access', msg, LogSource.access);
      return;
    }

    if (m.group(2) == null && msg.contains(' got answer: ')) {
      final parsed = parseDnsLogLine(msg, DateTime.now());
      if (parsed != null) {
        _recentDns.insert(0, parsed);
        if (_recentDns.length > 25) _recentDns.removeLast();
      }
      _emitLog(LogLevel.info, 'dns', msg, LogSource.dns);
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
      final checking = _burstCheckingRe.firstMatch(msg);
      if (checking != null) {
        _probingTag = checking.group(1);
        _probingUntil = DateTime.now().add(const Duration(seconds: 4));
      } else {
        final err = _burstErrorRe.firstMatch(msg);
        if (err != null) {
          _lastProbeError =
              '${CoreActivity.compactTag(err.group(1)!)}: ${err.group(2)!.trim()}';
          if (_probingTag == err.group(1)) _probingTag = null;
        }
      }
    } else if (fullModule.startsWith('app/dns') &&
        msg.contains(' got answer: ')) {
      final parsed = parseDnsLogLine(msg, DateTime.now());
      if (parsed != null) {
        _recentDns.insert(0, parsed);
        if (_recentDns.length > 25) _recentDns.removeLast();
      }
    }
    if (level == LogLevel.warning || level == LogLevel.error) {
      _recordError(module, msg, isError: level == LogLevel.error);
    }
    final source = fullModule.startsWith('app/dns')
        ? LogSource.dns
        : LogSource.core;
    _emitLog(level, module, msg, source);
  }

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
  }

  /// `libXray`'s `pingBatch` API rejects batches larger than 5 configs.
  static const int maxPingBatchSize = 5;

  /// Builds one `pingBatch` item `{xrayJson, outboundTag?}` for [server].
  ///
  /// `libXray` `pingBatch` reads only `outbounds` (ignoring inbounds/routing)
  /// and resolves the tested outbound via `outboundTag` -> `"proxy"` -> first.
  static Map<String, dynamic> buildAndroidPingItem(Server server) {
    final raw = server.kind == ServerKind.json
        ? server.config
        : {
            'outbounds': [
              {...server.config, 'tag': server.config['tag'] ?? 'proxy'},
            ],
          };
    final copy = (jsonDecode(jsonEncode(raw)) as Map).cast<String, dynamic>();
    normalizeXrayConfig(copy);
    final outbounds = ((copy['outbounds'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList();
    final payload = <String, dynamic>{'outbounds': outbounds};
    final primaryTag = server.primary['tag']?.toString();
    final outboundTag = (primaryTag != null && primaryTag.isNotEmpty)
        ? primaryTag
        : (server.kind == ServerKind.link ? 'proxy' : null);
    return {
      'xrayJson': jsonEncode(payload),
      'outboundTag': ?outboundTag,
    };
  }

  /// Runs in-process latency probes on Android via `libXray`'s `pingBatch`
  /// method (required on Android 10+ where spawning child binaries is blocked).
  Future<List<AndroidPingResult>> pingBatch(
    List<Server> servers, {
    String url = kDefaultProbeUrl,
    int timeoutSeconds = 8,
  }) async {
    if (servers.isEmpty) return const [];
    final all = <AndroidPingResult>[];
    for (var i = 0; i < servers.length; i += maxPingBatchSize) {
      final chunk = servers.sublist(
        i,
        (i + maxPingBatchSize).clamp(0, servers.length),
      );
      final configs = [for (final s in chunk) buildAndroidPingItem(s)];
      final raw = await _channel.invokeMethod<String>('pingBatch', {
        'configs': configs,
        'url': url,
        'timeout': timeoutSeconds,
      });
      if (raw == null || raw.isEmpty) {
        all.addAll(
          List.filled(
            chunk.length,
            const AndroidPingResult(ok: false, error: 'Empty ping response'),
          ),
        );
      } else {
        all.addAll(parseAndroidPingBatchResponse(raw, chunk.length));
      }
    }
    return all;
  }

  /// Parses the JSON envelope returned by `libXray` `pingBatch`.
  static List<AndroidPingResult> parseAndroidPingBatchResponse(
    String raw,
    int expectedCount,
  ) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      return List.filled(
        expectedCount,
        const AndroidPingResult(ok: false, error: 'Invalid ping response'),
      );
    }
    if (decoded['success'] == false) {
      final err = decoded['error']?.toString() ?? 'Ping failed';
      return List.filled(
        expectedCount,
        AndroidPingResult(ok: false, error: err),
      );
    }
    final data = decoded['data'] is Map ? decoded['data'] as Map : decoded;
    final list = (data['results'] as List?) ?? const [];
    final out = <AndroidPingResult>[];
    for (var i = 0; i < expectedCount; i++) {
      if (i >= list.length || list[i] is! Map) {
        out.add(const AndroidPingResult(ok: false, error: 'No ping result'));
        continue;
      }
      final item = list[i] as Map;
      final ok = item['success'] == true;
      final delay = (item['delay'] as num?)?.round();
      var err = item['error']?.toString() ?? '';
      // libXray uses 10000 for error and 11000 for timeout sentinels.
      final validDelay = ok && delay != null && delay >= 0 && delay < 10000;
      if (!validDelay && err.isEmpty) {
        err = delay == 11000 ? 'Timeout' : 'Ping failed';
      }
      out.add(
        AndroidPingResult(
          ok: validDelay,
          delayMs: validDelay ? (delay == 0 ? 1 : delay) : null,
          error: err,
        ),
      );
    }
    return out;
  }

  @override
  Future<void> overrideBalancer(String balancerTag, String? targetTag) async {
    throw CoreStartException(
      'Manual balancer pinning is not supported in embedded $platformLabel libXray yet',
    );
  }

  @override
  Future<void> stop() async {
    _stopping = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    _metricsClient?.close(force: true);
    _metricsClient = null;
    _metricsPort = null;
    if (_running) {
      try {
        await _channel.invokeMethod<void>('stop');
      } catch (_) {}
      _running = false;
      _emitLog(LogLevel.info, 'vpn', '$platformLabel VPN stopped');
    }
    _resetActivity();
    if (!_activity.isClosed) _activity.add(CoreActivity.idle);
  }

  @override
  void dispose() {
    _stopping = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    _metricsClient?.close(force: true);
    _metricsClient = null;
    if (!_traffic.isClosed) _traffic.close();
    if (!_activity.isClosed) _activity.close();
    if (!_logs.isClosed) _logs.close();
    if (!_crashes.isClosed) _crashes.close();
  }

  /// Active metrics port when attached.
  int? get metricsPort => _metricsPort;
}

/// iOS [ProxyCore] backed by `NEPacketTunnelProvider` + embedded
/// `LibXray.xcframework` over the `rentgen/ios_vpn` MethodChannel.
class IosXrayCore extends AndroidXrayCore {
  IosXrayCore({MethodChannel? channel})
    : super(
        channel: channel ?? const MethodChannel('rentgen/ios_vpn'),
        platformLabel: 'iOS',
        tunName: 'utun0',
      );
}
