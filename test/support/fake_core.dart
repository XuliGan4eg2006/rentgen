import 'dart:async';

import 'package:rentgen/core/proxy_core.dart';
import 'package:rentgen/models/core_activity.dart';
import 'package:rentgen/models/log_entry.dart';

/// A [ProxyCore] that starts and stops without a real Xray process.
class FakeCore implements ProxyCore {
  final _traffic = StreamController<TrafficSample>.broadcast();
  final _activity = StreamController<CoreActivity>.broadcast();
  final _logs = StreamController<LogEntry>.broadcast();
  final _crashes = StreamController<int>.broadcast();
  bool _running = false;
  bool failStart = false;
  int startCount = 0;
  int stopCount = 0;
  Map<String, dynamic>? lastConfig;
  int? lastApiPort;
  final List<(String balancer, String? target)> overrides = [];

  @override
  bool get isRunning => _running;
  @override
  int? get pid => _running ? 4242 : null;
  @override
  Stream<TrafficSample> get traffic => _traffic.stream;
  @override
  Stream<CoreActivity> get activity => _activity.stream;
  @override
  Stream<LogEntry> get logs => _logs.stream;
  @override
  Stream<int> get crashes => _crashes.stream;

  @override
  Future<void> start(
    Map<String, dynamic> config, {
    required int readyPort,
    required int metricsPort,
    int? apiPort,
  }) async {
    startCount++;
    if (failStart) throw CoreStartException('Simulated start failure');
    _running = true;
    lastConfig = config;
    lastApiPort = apiPort;
    final meta = CoreConfigMeta.fromConfig(config);
    _activity.add(
      XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: const {},
        outboundTraffic: const {},
        probingUntil: meta.hasObservatory
            ? DateTime.now().add(const Duration(seconds: 10))
            : null,
      ),
    );
  }

  @override
  Future<void> stop() async {
    stopCount++;
    _running = false;
    _activity.add(CoreActivity.idle);
  }

  @override
  Future<void> overrideBalancer(String balancerTag, String? targetTag) async {
    overrides.add((balancerTag, targetTag));
  }

  /// Delivers a traffic sample as the real core does, about once a second
  /// while running.
  void emitTraffic(double downBps, double upBps) =>
      _traffic.add(TrafficSample(downBps, upBps));

  /// Delivers a core activity snapshot as the real core does.
  void emitActivity(CoreActivity snapshot) => _activity.add(snapshot);

  /// Simulates an unexpected process exit with [code].
  void emitCrash(int code) {
    _running = false;
    if (!_activity.isClosed) _activity.add(CoreActivity.idle);
    if (!_crashes.isClosed) _crashes.add(code);
  }

  @override
  void dispose() {
    if (!_traffic.isClosed) _traffic.close();
    if (!_activity.isClosed) _activity.close();
    if (!_logs.isClosed) _logs.close();
    if (!_crashes.isClosed) _crashes.close();
  }
}
