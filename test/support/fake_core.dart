import 'dart:async';

import 'package:rentgen/core/proxy_core.dart';
import 'package:rentgen/models/log_entry.dart';

/// A [ProxyCore] that starts and stops without a real Xray process.
class FakeCore implements ProxyCore {
  final _traffic = StreamController<TrafficSample>.broadcast();
  final _logs = StreamController<LogEntry>.broadcast();
  final _crashes = StreamController<int>.broadcast();
  bool _running = false;

  @override
  bool get isRunning => _running;
  @override
  int? get pid => _running ? 4242 : null;
  @override
  Stream<TrafficSample> get traffic => _traffic.stream;
  @override
  Stream<LogEntry> get logs => _logs.stream;
  @override
  Stream<int> get crashes => _crashes.stream;

  @override
  Future<void> start(
    Map<String, dynamic> config, {
    required int readyPort,
    required int metricsPort,
  }) async {
    _running = true;
  }

  @override
  Future<void> stop() async {
    _running = false;
  }

  /// Delivers a traffic sample as the real core does, about once a second
  /// while running.
  void emitTraffic(double downBps, double upBps) =>
      _traffic.add(TrafficSample(downBps, upBps));
}
