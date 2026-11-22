import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/server.dart';
import 'paths.dart';

/// Match Tuiray's private probe config, preserving profile routing/balancers.
Map<String, dynamic> buildPingConfig(Server server, int port) {
  final config = jsonDecode(
    jsonEncode(
      server.kind == ServerKind.json
          ? server.config
          : {
              'outbounds': [server.config],
            },
    ),
  ) as Map<String, dynamic>;
  final sniffing = ((config['inbounds'] as List?) ?? [])
      .whereType<Map>()
      .map((i) => i['sniffing'])
      .whereType<Map>()
      .firstOrNull;
  config['inbounds'] = [
    {
      'tag': 'socks',
      'listen': '127.0.0.1',
      'port': port,
      'protocol': 'socks',
      'settings': {'auth': 'noauth', 'udp': true},
      'sniffing':
          sniffing ??
          {
            'enabled': true,
            'destOverride': ['http', 'tls', 'quic'],
            'routeOnly': false,
          },
    },
  ];
  config['log'] = {'loglevel': 'error'};
  // App control listeners must not collide with the active connection.
  config.remove('metrics');
  config.remove('api');
  return config;
}

/// Time a real HTTP request through SOCKS, up to the first response byte.
Future<int> socksPing(
  int port, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final watch = Stopwatch()..start();
  final socket = await Socket.connect('127.0.0.1', port, timeout: timeout);
  final input = StreamIterator(socket.expand((chunk) => chunk));
  Future<List<int>> read(int count) async {
    final bytes = <int>[];
    for (var i = 0; i < count; i++) {
      if (!await input.moveNext()) {
        throw const SocketException('Proxy closed connection');
      }
      bytes.add(input.current);
    }
    return bytes;
  }

  Future<int> request() async {
    socket.add([5, 1, 0]);
    final greeting = await read(2);
    if (greeting[0] != 5 || greeting[1] != 0) {
      throw const SocketException('SOCKS handshake rejected');
    }
    final host = ascii.encode('cp.cloudflare.com');
    socket.add([5, 1, 0, 3, host.length, ...host, 0, 80]);
    final reply = await read(4);
    if (reply[0] != 5 || reply[1] != 0) {
      throw const SocketException('SOCKS CONNECT failed');
    }
    final addressLength = switch (reply[3]) {
      1 => 4,
      3 => (await read(1)).first,
      4 => 16,
      _ => throw const SocketException('Invalid SOCKS address'),
    };
    await read(addressLength + 2);
    socket.add(
      ascii.encode(
        'GET /generate_204 HTTP/1.1\r\n'
        'Host: cp.cloudflare.com\r\nUser-Agent: Rentgen/1.0\r\n'
        'Connection: close\r\n\r\n',
      ),
    );
    await read(1);
    return watch.elapsedMilliseconds.clamp(1, 1 << 30);
  }

  try {
    return await request().timeout(timeout);
  } finally {
    socket.destroy();
    await input.cancel();
  }
}

/// Each profile gets its own Xray process; never touches the connected core.
class LatencyTester {
  LatencyTester({this.timeout = const Duration(seconds: 8), this.attempts = 2});
  final Duration timeout;
  final int attempts;
  final _processes = <Process>{};
  final _active = <Future<int>>{};
  final _stopping = <Process, Future<void>>{};
  bool _closed = false;
  Future<void>? _closeFuture;
  bool get isCancelled => _closed;

  Future<void> close() {
    _closed = true;
    return _closeFuture ??= _close();
  }

  Future<void> _close() async {
    await Future.wait(_processes.toList().map(_stop));
    // Also wait for probes still allocating ports or starting their process.
    await Future.wait(
      _active.toList().map((task) async {
        try {
          await task;
        } catch (_) {
          /* Cancellation is expected. */
        }
      }),
    );
  }

  Future<void> _stop(Process process) =>
      _stopping.putIfAbsent(process, () => _terminate(process));

  Future<void> _terminate(Process process) async {
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
    }
    _processes.remove(process);
  }

  Future<int> probe(Server server, AppPaths paths) {
    if (_closed) return Future.error(StateError('Latency check cancelled'));
    final task = _probe(server, paths);
    _active.add(task);
    return task.whenComplete(() => _active.remove(task));
  }

  Future<int> _probe(Server server, AppPaths paths) async {
    if (_closed) throw StateError('Latency check cancelled');
    final listener = await ServerSocket.bind('127.0.0.1', 0);
    final port = listener.port;
    await listener.close();
    await paths.runDir.create(recursive: true);
    final directory = await paths.runDir.createTemp('ping-');
    Process? process;
    try {
      final config = File('${directory.path}/config.json');
      await config.writeAsString(jsonEncode(buildPingConfig(server, port)));
      if (!Platform.isWindows) await Process.run('chmod', ['600', config.path]);
      if (_closed) throw StateError('Latency check cancelled');
      final p = await Process.start(
        paths.xrayBinary,
        ['run', '-c', config.path],
        environment: {'XRAY_LOCATION_ASSET': paths.coreDir.path},
        workingDirectory: paths.coreDir.path,
      );
      process = p;
      _processes.add(p);
      p.stdout.drain<void>();
      p.stderr.drain<void>();
      if (_closed) throw StateError('Latency check cancelled');
      var exited = false;
      unawaited(p.exitCode.then((_) => exited = true));
      final deadline = DateTime.now().add(timeout);
      var ready = false;
      while (!_closed && !exited && DateTime.now().isBefore(deadline)) {
        try {
          final socket = await Socket.connect(
            '127.0.0.1',
            port,
            timeout: const Duration(milliseconds: 400),
          );
          socket.destroy();
          ready = true;
          break;
        } on SocketException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      if (!ready || _closed || exited) {
        throw StateError('Probe Xray did not start');
      }
      int? best;
      Object? lastError;
      for (var attempt = 0; attempt < attempts && !_closed; attempt++) {
        try {
          final ms = await socksPing(port, timeout: timeout);
          if (best == null || ms < best) best = ms;
        } catch (error) {
          lastError = error;
        }
      }
      if (best == null) throw lastError ?? StateError('No reply through proxy');
      return best;
    } finally {
      if (process != null) await _stop(process);
      await directory.delete(recursive: true);
    }
  }
}

/// Runs [tasks] with at most [concurrency] in flight.
Future<List<T>> runPool<T>(
  List<Future<T> Function()> tasks, {
  int concurrency = 4,
}) async {
  final results = List<T?>.filled(tasks.length, null);
  var next = 0;
  Future<void> worker() async {
    while (next < tasks.length) {
      final i = next++;
      results[i] = await tasks[i]();
    }
  }

  await Future.wait(
    List.generate(
      concurrency.clamp(1, tasks.length.clamp(1, 1 << 20)),
      (_) => worker(),
    ),
  );
  return results.cast<T>();
}
