import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/server.dart';
import 'config_builder.dart';
import 'paths.dart';

const _replacedPingInboundProtocols = {'socks', 'http', 'tun', 'mixed'};

/// Match Tuiray's private probe config, preserving profile routing/balancers
/// and internal loopback inbounds (e.g. `lo-in-1` `dokodemo-door` port 0).
Map<String, dynamic> buildPingConfig(Server server, int port) {
  final config =
      jsonDecode(
            jsonEncode(
              server.kind == ServerKind.json
                  ? server.config
                  : {
                      'outbounds': [server.config],
                    },
            ),
          )
          as Map<String, dynamic>;
  final originalInbounds = ((config['inbounds'] as List?) ?? const [])
      .whereType<Map>()
      .map((m) => m.cast<String, dynamic>())
      .toList();
  final sniffing = originalInbounds
      .map((i) => i['sniffing'])
      .whereType<Map>()
      .firstOrNull;
  // Preserve internal portless inbounds (such as `dokodemo-door` with port 0)
  // used by multi-tier loopback balancers (`tier-0 -> lo-out-1 -> lo-in-1`).
  final internalInbounds = [
    for (final ib in originalInbounds)
      if (!_replacedPingInboundProtocols.contains(ib['protocol']) &&
          ((ib['port'] as num?)?.toInt() ?? 0) == 0)
        ib,
  ];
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
    ...internalInbounds,
  ];
  config['log'] = {'loglevel': 'error'};
  // App control listeners must not collide with the active connection.
  config.remove('metrics');
  config.remove('api');
  config.remove('remarks');
  normalizeXrayConfig(config);
  return config;
}

/// Builds a single Xray config that tests many [ServerKind.link] servers at
/// once, binding one local SOCKS inbound per server and routing it 1:1 to that
/// server's outbound. Avoids spawning a separate Xray process per link.
Map<String, dynamic> buildBatchPingConfig(
  List<({Server server, int port})> entries,
) {
  final inbounds = <Map<String, dynamic>>[];
  final outbounds = <Map<String, dynamic>>[];
  final rules = <Map<String, dynamic>>[];
  for (final (i, entry) in entries.indexed) {
    final inTag = 'in-$i';
    final outTag = 'out-$i';
    inbounds.add({
      'tag': inTag,
      'listen': '127.0.0.1',
      'port': entry.port,
      'protocol': 'socks',
      'settings': {'auth': 'noauth', 'udp': true},
    });
    final outbound =
        (jsonDecode(jsonEncode(entry.server.config)) as Map)
            .cast<String, dynamic>()
          ..['tag'] = outTag;
    outbounds.add(outbound);
    rules.add({
      'type': 'field',
      'inboundTag': [inTag],
      'outboundTag': outTag,
    });
  }
  final config = <String, dynamic>{
    'log': {'loglevel': 'error'},
    'inbounds': inbounds,
    'outbounds': outbounds,
    'routing': {'rules': rules},
  };
  normalizeXrayConfig(config);
  return config;
}

const kDefaultProbeUrl = 'http://cp.cloudflare.com/generate_204';

typedef _ParsedProbeUrl = ({
  String host,
  int port,
  bool isHttps,
  String path,
  String hostHeader,
});

bool isValidProbeUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  return uri.host.isNotEmpty;
}

_ParsedProbeUrl _parseProbeUrl(String url) {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw FormatException('Invalid probe URL: $url');
  }
  final isHttps = uri.scheme == 'https';
  final port = uri.hasPort ? uri.port : (isHttps ? 443 : 80);
  final basePath = uri.path.isEmpty ? '/' : uri.path;
  final path = uri.hasQuery ? '$basePath?${uri.query}' : basePath;
  final formattedHost = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  final defaultPort = isHttps ? 443 : 80;
  final hostHeader = port == defaultPort
      ? formattedHost
      : '$formattedHost:$port';
  return (
    host: uri.host,
    port: port,
    isHttps: isHttps,
    path: path,
    hostHeader: hostHeader,
  );
}

List<int> _httpProbeRequest(_ParsedProbeUrl target) => ascii.encode(
  'GET ${target.path} HTTP/1.1\r\n'
  'Host: ${target.hostHeader}\r\n'
  'User-Agent: Rentgen/1.0\r\n'
  'Connection: close\r\n\r\n',
);

class _RawSocketChannel {
  _RawSocketChannel(this.socket) {
    socket.writeEventsEnabled = false;
    subscription = socket.listen(
      (event) {
        if (event == RawSocketEvent.read) {
          final chunk = socket.read();
          if (chunk != null && chunk.isNotEmpty) {
            _buffer.addAll(chunk);
            _wakeRead();
          }
        } else if (event == RawSocketEvent.write) {
          _wakeWrite();
        } else if (event == RawSocketEvent.readClosed ||
            event == RawSocketEvent.closed) {
          _closed = true;
          _wakeRead();
          _wakeWrite();
        }
      },
      onError: (Object error) {
        _error = error;
        _closed = true;
        _wakeRead();
        _wakeWrite();
      },
      onDone: () {
        _closed = true;
        _wakeRead();
        _wakeWrite();
      },
    );
  }

  final RawSocket socket;
  late final StreamSubscription<RawSocketEvent> subscription;
  final _buffer = <int>[];
  bool _closed = false;
  Object? _error;
  Completer<void>? _readWaiter;
  Completer<void>? _writeWaiter;

  void _wakeRead() {
    final w = _readWaiter;
    if (w != null && !w.isCompleted) {
      _readWaiter = null;
      w.complete();
    }
  }

  void _wakeWrite() {
    final w = _writeWaiter;
    if (w != null && !w.isCompleted) {
      _writeWaiter = null;
      w.complete();
    }
  }

  Future<void> writeAll(List<int> data) async {
    var offset = 0;
    while (offset < data.length) {
      if (_error != null) throw _error!;
      if (_closed) throw const SocketException('Proxy closed connection');
      final written = socket.write(data, offset);
      if (written > 0) {
        offset += written;
      } else {
        final w = Completer<void>();
        _writeWaiter = w;
        socket.writeEventsEnabled = true;
        await w.future;
      }
    }
  }

  Future<List<int>> readExact(int count) async {
    while (_buffer.length < count) {
      if (_error != null) throw _error!;
      if (_closed) throw const SocketException('Proxy closed connection');
      final w = Completer<void>();
      _readWaiter = w;
      await w.future;
    }
    final out = _buffer.sublist(0, count);
    _buffer.removeRange(0, count);
    return out;
  }
}

/// Time a real HTTP/HTTPS request through SOCKS5, up to the first response byte.
Future<int> socksPing(
  int port, {
  Duration timeout = const Duration(seconds: 8),
  String url = kDefaultProbeUrl,
  String proxyHost = '127.0.0.1',
}) async {
  final target = _parseProbeUrl(url);
  final hostBytes = utf8.encode(target.host);
  if (hostBytes.length > 255) {
    throw FormatException('Probe host is too long: ${target.host}');
  }

  final watch = Stopwatch()..start();
  final raw = await RawSocket.connect(proxyHost, port, timeout: timeout);
  final channel = _RawSocketChannel(raw);
  RawSecureSocket? secure;
  _RawSocketChannel? secureChannel;
  var transferred = false;

  Future<int> request() async {
    await channel.writeAll(const [5, 1, 0]);
    final greeting = await channel.readExact(2);
    if (greeting[0] != 5 || greeting[1] != 0) {
      throw const SocketException('SOCKS handshake rejected');
    }
    await channel.writeAll([
      5,
      1,
      0,
      3,
      hostBytes.length,
      ...hostBytes,
      (target.port >> 8) & 0xff,
      target.port & 0xff,
    ]);
    final reply = await channel.readExact(4);
    if (reply[0] != 5 || reply[1] != 0) {
      throw SocketException('SOCKS CONNECT failed (code ${reply[1]})');
    }
    final addressLength = switch (reply[3]) {
      1 => 4,
      3 => (await channel.readExact(1)).first,
      4 => 16,
      _ => throw const SocketException('Invalid SOCKS address'),
    };
    await channel.readExact(addressLength + 2);

    final reqBytes = _httpProbeRequest(target);
    if (target.isHttps) {
      transferred = true;
      secure = await RawSecureSocket.secure(
        raw,
        subscription: channel.subscription,
        host: target.host,
      );
      secureChannel = _RawSocketChannel(secure!);
      await secureChannel!.writeAll(reqBytes);
      await secureChannel!.readExact(1);
    } else {
      await channel.writeAll(reqBytes);
      await channel.readExact(1);
    }
    return watch.elapsedMilliseconds.clamp(1, 1 << 30);
  }

  try {
    return await request().timeout(timeout);
  } finally {
    await secureChannel?.subscription.cancel();
    if (secure != null) {
      try {
        secure!.shutdown(SocketDirection.both);
      } catch (_) {}
      await secure!.close();
    } else {
      if (!transferred) {
        await channel.subscription.cancel();
      }
      try {
        raw.shutdown(SocketDirection.both);
      } catch (_) {}
      await raw.close();
    }
  }
}

/// Time one direct HTTP/HTTPS request without using any proxy, up to the first response byte.
Future<int> directPing(
  String url, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final target = _parseProbeUrl(url);
  final watch = Stopwatch()..start();
  final Socket socket = target.isHttps
      ? await SecureSocket.connect(target.host, target.port, timeout: timeout)
      : await Socket.connect(target.host, target.port, timeout: timeout);
  final input = StreamIterator(socket.expand((chunk) => chunk));
  try {
    socket.add(_httpProbeRequest(target));
    await socket.flush().timeout(timeout);
    final hasByte = await input.moveNext().timeout(timeout);
    if (!hasByte) {
      throw const SocketException('No response');
    }
    return watch.elapsedMilliseconds.clamp(1, 1 << 30);
  } finally {
    socket.destroy();
    await input.cancel();
  }
}

/// Each profile gets its own Xray process; never touches the connected core.
class LatencyTester {
  LatencyTester({
    this.timeout = const Duration(seconds: 8),
    this.attempts = 2,
    this.url = kDefaultProbeUrl,
  });
  final Duration timeout;
  final int attempts;
  final String url;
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
        environment: xrayProcessEnvironment(paths.coreDir.path),
        workingDirectory: paths.coreDir.path,
      );
      process = p;
      _processes.add(p);
      final output = <String>[];
      void collect(String line) {
        final t = line.trim();
        if (t.isEmpty) return;
        output.add(t);
        if (output.length > 20) output.removeAt(0);
      }
      p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(collect, onError: (_) {});
      p.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(collect, onError: (_) {});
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
        final detail = output
            .where(
              (l) =>
                  l.contains('Failed') ||
                  l.contains('failed') ||
                  l.contains('[Error]'),
            )
            .lastOrNull;
        throw StateError(
          detail != null
              ? 'Probe Xray failed: ${detail.length > 180 ? '${detail.substring(0, 180)}…' : detail}'
              : 'Probe Xray did not start',
        );
      }
      int? best;
      Object? lastError;
      for (var attempt = 0; attempt < attempts && !_closed; attempt++) {
        try {
          final ms = await socksPing(port, timeout: timeout, url: url);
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

  /// Probes a batch of single-outbound [ServerKind.link] servers using a single
  /// shared Xray process. Falls back to individual [probe] calls if the shared
  /// process fails to start (e.g. one malformed outbound in the batch).
  Future<void> probeBatch(
    List<Server> servers,
    AppPaths paths, {
    required void Function(Server server, int? ms, Object? error) onResult,
    void Function(Server server)? onStart,
    int concurrency = 4,
  }) async {
    if (_closed || servers.isEmpty) return;
    if (servers.length == 1) {
      final server = servers.first;
      onStart?.call(server);
      try {
        final ms = await probe(server, paths);
        onResult(server, ms, null);
      } catch (e) {
        onResult(server, null, e);
      }
      return;
    }

    // Reserve distinct loopback ports for all servers in this batch.
    final sockets = <ServerSocket>[];
    final entries = <({Server server, int port})>[];
    try {
      for (final s in servers) {
        final sock = await ServerSocket.bind('127.0.0.1', 0);
        sockets.add(sock);
        entries.add((server: s, port: sock.port));
      }
    } finally {
      for (final sock in sockets) {
        await sock.close();
      }
    }
    if (_closed) return;

    await paths.runDir.create(recursive: true);
    final directory = await paths.runDir.createTemp('ping-batch-');
    Process? process;
    var started = false;
    try {
      final config = File('${directory.path}/config.json');
      await config.writeAsString(jsonEncode(buildBatchPingConfig(entries)));
      if (!Platform.isWindows) await Process.run('chmod', ['600', config.path]);
      if (_closed) return;
      final p = await Process.start(
        paths.xrayBinary,
        ['run', '-c', config.path],
        environment: xrayProcessEnvironment(paths.coreDir.path),
        workingDirectory: paths.coreDir.path,
      );
      process = p;
      _processes.add(p);
      p.stdout.drain<void>();
      p.stderr.drain<void>();
      var exited = false;
      unawaited(p.exitCode.then((_) => exited = true));
      final readyPort = entries.first.port;
      final deadline = DateTime.now().add(timeout);
      while (!_closed && !exited && DateTime.now().isBefore(deadline)) {
        try {
          final socket = await Socket.connect(
            '127.0.0.1',
            readyPort,
            timeout: const Duration(milliseconds: 400),
          );
          socket.destroy();
          started = true;
          break;
        } on SocketException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      if (started && !_closed && !exited) {
        await runPool<void>([
          for (final entry in entries)
            () async {
              if (_closed) return;
              onStart?.call(entry.server);
              int? best;
              Object? lastError;
              for (var attempt = 0; attempt < attempts && !_closed; attempt++) {
                try {
                  final ms = await socksPing(
                    entry.port,
                    timeout: timeout,
                    url: url,
                  );
                  if (best == null || ms < best) best = ms;
                } catch (e) {
                  lastError = e;
                }
              }
              if (!_closed) {
                onResult(
                  entry.server,
                  best,
                  best == null
                      ? (lastError ?? StateError('No reply through proxy'))
                      : null,
                );
              }
            },
        ], concurrency: concurrency);
      }
    } finally {
      if (process != null) await _stop(process);
      await directory.delete(recursive: true);
    }

    // If the batch process failed to boot (e.g. a broken outbound), fall back
    // to isolated per-server probes so healthy configs still get measured.
    if (!started && !_closed) {
      await runPool<void>([
        for (final server in servers)
          () async {
            if (_closed) return;
            onStart?.call(server);
            try {
              final ms = await probe(server, paths);
              if (!_closed) onResult(server, ms, null);
            } catch (e) {
              if (!_closed) onResult(server, null, e);
            }
          },
      ], concurrency: concurrency);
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
