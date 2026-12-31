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
}
