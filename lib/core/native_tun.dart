import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

/// A saved macOS VPN profile. No root subprocess, password, or PID is owned by
/// Flutter; only confirmed NetworkExtension status ends a session.
class NativeTunSession {
  NativeTunSession({
    required this.onLine,
    this.channel = const MethodChannel('rentgen/vpn'),
    this.pollInterval = const Duration(seconds: 1),
    this.connectTimeout = const Duration(seconds: 30),
    this.stopTimeout = const Duration(seconds: 30),
  });

  final void Function(String) onLine;
  final MethodChannel channel;
  final Duration pollInterval;
  final Duration connectTimeout;
  final Duration stopTimeout;
  final _exit = Completer<int>();
  Timer? _timer;
  bool _polling = false;
  bool _active = false;
  Future<void>? _stopFuture;

  bool get isRunning => _active;
  Future<int> get exitCode => _exit.future;

  Future<Map<String, dynamic>> _status() async => Map<String, dynamic>.from(
    await channel
            .invokeMapMethod<String, dynamic>('status')
            .timeout(const Duration(seconds: 5)) ??
        const {},
  );

  Future<void> start(Map<String, dynamic> config) async {
    final availability = await channel
        .invokeMapMethod<String, dynamic>('availability')
        .timeout(const Duration(seconds: 5));
    if (availability?['available'] != true) {
      throw StateError(
        availability?['reason'] as String? ?? 'Native VPN is unavailable.',
      );
    }
    _active = true;
    onLine(
      'rentgen-tun: Preparing Rentgen VPN. If prompted, allow the VPN '
      'configuration and enable Rentgen in System Settings → '
      'General → Login Items & Extensions → Network Extensions.',
    );
    // First installation may wait for the user to approve the system extension.
    // stop() cancels pending activation if this deadline expires.
    await channel
        .invokeMethod<void>('start', {'config': jsonEncode(config)})
        .timeout(const Duration(minutes: 3));
    final started = DateTime.now();
    while (DateTime.now().difference(started) < connectTimeout) {
      final status = await _status();
      final state = status['status'];
      if (state == 'connected' || state == 'reasserting') {
        onLine('rentgen-tun: macOS VPN connected');
        _monitor();
        return;
      }
      if (state == 'unavailable' ||
          ((state == 'invalid' || state == 'disconnected') &&
              DateTime.now().difference(started) >
                  const Duration(seconds: 2))) {
        throw StateError(
          status['error'] as String? ?? 'macOS could not start the VPN.',
        );
      }
      await Future<void>.delayed(pollInterval);
    }
    throw TimeoutException(
      'macOS did not confirm the VPN connection',
      connectTimeout,
    );
  }

  /// Reattach after the Flutter UI restarts while the system VPN stays active.
  Future<bool> restore() async {
    final state = (await _status())['status'];
    if (!const [
      'connected',
      'reasserting',
      'connecting',
      'disconnecting',
    ].contains(state)) {
      return false;
    }
    _active = true;
    _monitor();
    return true;
  }

  void _monitor() {
    _timer?.cancel();
    _timer = Timer.periodic(pollInterval, (_) => unawaited(_poll()));
  }

  Future<void> _poll() async {
    if (_polling || !_active || _stopFuture != null) return;
    _polling = true;
    try {
      final status = await _status();
      if (const ['disconnected', 'invalid'].contains(status['status'])) {
        final error = status['error'];
        if (error is String) onLine('rentgen-error: $error');
        _finish(error == null ? 0 : 1);
        return;
      }
      final text = await channel
          .invokeMethod<String>('logs')
          .timeout(const Duration(seconds: 3));
      if (text != null) {
        for (final line in const LineSplitter().convert(text)) {
          onLine(line);
        }
      }
    } catch (_) {
      // A failed status query is not evidence that the VPN disconnected.
    } finally {
      _polling = false;
    }
  }

  Future<void> stop() => _stopFuture ??= _stop().whenComplete(() {
    _stopFuture = null; // A failed disconnect must remain retryable.
  });

  Future<void> _stop() async {
    if (!_active) return;
    onLine('rentgen-tun: Asking macOS to close the tunnel');
    await channel
        .invokeMethod<void>('stop')
        .timeout(const Duration(seconds: 5));
    final deadline = DateTime.now().add(stopTimeout);
    while (DateTime.now().isBefore(deadline)) {
      final state = (await _status())['status'];
      if (const ['disconnected', 'invalid'].contains(state)) {
        _finish(0);
        onLine('rentgen-tun: macOS confirmed the tunnel is closed');
        return;
      }
      await Future<void>.delayed(pollInterval);
    }
    // Preserve _active and monitoring, so the UI can retry and reflect the VPN.
    _monitor();
    throw TimeoutException(
      'macOS has not confirmed VPN disconnection',
      stopTimeout,
    );
  }

  void _finish(int code) {
    _active = false;
    _timer?.cancel();
    if (!_exit.isCompleted) _exit.complete(code);
  }
}
