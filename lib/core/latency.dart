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

List<int> _httpProbeRequest(_ParsedProbeUrl target, {bool keepAlive = false}) =>
    ascii.encode(
      'GET ${target.path} HTTP/1.1\r\n'
      'Host: ${target.hostHeader}\r\n'
      'User-Agent: Rentgen/1.0\r\n'
      'Connection: ${keepAlive ? 'keep-alive' : 'close'}\r\n\r\n',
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

  /// Reads bytes until [delimiter] is matched (inclusive), capped at [maxBytes].
  Future<List<int>> readUntil(List<int> delimiter, {int maxBytes = 16384}) async {
    var searchFrom = 0;
    while (true) {
      final limit = _buffer.length - delimiter.length;
      for (var i = searchFrom; i <= limit; i++) {
        var matched = true;
        for (var j = 0; j < delimiter.length; j++) {
          if (_buffer[i + j] != delimiter[j]) {
            matched = false;
            break;
          }
        }
        if (matched) {
          final end = i + delimiter.length;
          final out = _buffer.sublist(0, end);
          _buffer.removeRange(0, end);
          return out;
        }
      }
      if (_buffer.length > maxBytes) {
        throw const FormatException('HTTP response header too large');
      }
      searchFrom = limit > 0 ? limit : 0;
      if (_error != null) throw _error!;
      if (_closed) throw const SocketException('Proxy closed connection');
      final w = Completer<void>();
      _readWaiter = w;
      await w.future;
    }
  }
}

const _crlf = [13, 10];
const _crlfCrlf = [13, 10, 13, 10];
const _maxDrainBodyBytes = 65536;

/// Reads an HTTP response from [channel], recording time-to-first-byte on [watch].
/// When [drainForReuse] is true, drains the headers and body (like Throne /
/// Go's `http.Client`) so the HTTP/1.1 keep-alive connection can be reused on
/// the next warm attempt.
Future<({int ms, bool canReuse})> _readHttpProbeResponse(
  _RawSocketChannel channel,
  Stopwatch watch, {
  required bool drainForReuse,
}) async {
  final first = await channel.readExact(1);
  final ms = watch.elapsedMilliseconds.clamp(1, 1 << 30);
  if (!drainForReuse) return (ms: ms, canReuse: false);

  try {
    final rest = await channel.readUntil(_crlfCrlf);
    final headerText = latin1.decode([...first, ...rest]);
    final lines = headerText.split('\r\n');
    if (lines.isEmpty) return (ms: ms, canReuse: false);

    final statusMatch = RegExp(
      r'^HTTP/(\d+\.\d+)\s+(\d{3})',
    ).firstMatch(lines.first);
    if (statusMatch == null) return (ms: ms, canReuse: false);
    final httpVersion = statusMatch.group(1)!;
    final statusCode = int.parse(statusMatch.group(2)!);

    final headers = <String, String>{};
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i];
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      final key = line.substring(0, colon).trim().toLowerCase();
      final val = line.substring(colon + 1).trim().toLowerCase();
      headers[key] = headers.containsKey(key) ? '${headers[key]},$val' : val;
    }

    final conn = headers['connection'] ?? '';
    if (conn.contains('close') ||
        (httpVersion == '1.0' && !conn.contains('keep-alive'))) {
      return (ms: ms, canReuse: false);
    }

    // 1xx, 204 No Content, and 304 Not Modified never have a response body.
    if (statusCode == 204 ||
        statusCode == 304 ||
        (statusCode >= 100 && statusCode < 200)) {
      return (ms: ms, canReuse: true);
    }

    final te = headers['transfer-encoding'] ?? '';
    if (te.contains('chunked')) {
      var drained = 0;
      while (true) {
        final sizeLine = latin1.decode(await channel.readUntil(_crlf)).trim();
        final semi = sizeLine.indexOf(';');
        final hex = (semi >= 0 ? sizeLine.substring(0, semi) : sizeLine).trim();
        final chunkSize = int.tryParse(hex, radix: 16);
        if (chunkSize == null || chunkSize < 0) {
          return (ms: ms, canReuse: false);
        }
        if (chunkSize == 0) {
          // Consume trailing headers / final CRLF.
          while (true) {
            final trailer = await channel.readUntil(_crlf);
            if (trailer.length == 2) break;
          }
          return (ms: ms, canReuse: true);
        }
        drained += chunkSize;
        if (drained > _maxDrainBodyBytes) return (ms: ms, canReuse: false);
        await channel.readExact(chunkSize + 2); // chunk payload + trailing CRLF
      }
    }

    final clHeader = headers['content-length'];
    if (clHeader != null) {
      final length = int.tryParse(clHeader.split(',').first.trim());
      if (length == null || length < 0 || length > _maxDrainBodyBytes) {
        return (ms: ms, canReuse: false);
      }
      if (length > 0) await channel.readExact(length);
      return (ms: ms, canReuse: true);
    }

    return (ms: ms, canReuse: false);
  } catch (_) {
    // First byte already arrived so the ping itself succeeded; just don't reuse.
    return (ms: ms, canReuse: false);
  }
}

class _SocksHttpSession {
  _SocksHttpSession._({
    required this.raw,
    required this.rawChannel,
    this.secure,
    this.secureChannel,
  });

  final RawSocket raw;
  final _RawSocketChannel rawChannel;
  final RawSecureSocket? secure;
  final _RawSocketChannel? secureChannel;

  _RawSocketChannel get activeChannel => secureChannel ?? rawChannel;

  static Future<_SocksHttpSession> open({
    required String proxyHost,
    required int port,
    required _ParsedProbeUrl target,
    required List<int> hostBytes,
    required Duration timeout,
  }) async {
    final raw = await RawSocket.connect(proxyHost, port, timeout: timeout);
    final rawChannel = _RawSocketChannel(raw);
    RawSecureSocket? secure;
    _RawSocketChannel? secureChannel;
    var transferred = false;
    try {
      Future<void> handshake() async {
        await rawChannel.writeAll(const [5, 1, 0]);
        final greeting = await rawChannel.readExact(2);
        if (greeting[0] != 5 || greeting[1] != 0) {
          throw const SocketException('SOCKS handshake rejected');
        }
        await rawChannel.writeAll([
          5,
          1,
          0,
          3,
          hostBytes.length,
          ...hostBytes,
          (target.port >> 8) & 0xff,
          target.port & 0xff,
        ]);
        final reply = await rawChannel.readExact(4);
        if (reply[0] != 5 || reply[1] != 0) {
          throw SocketException('SOCKS CONNECT failed (code ${reply[1]})');
        }
        final addressLength = switch (reply[3]) {
          1 => 4,
          3 => (await rawChannel.readExact(1)).first,
          4 => 16,
          _ => throw const SocketException('Invalid SOCKS address'),
        };
        await rawChannel.readExact(addressLength + 2);

        if (target.isHttps) {
          transferred = true;
          secure = await RawSecureSocket.secure(
            raw,
            subscription: rawChannel.subscription,
            host: target.host,
          );
          secureChannel = _RawSocketChannel(secure!);
        }
      }

      await handshake().timeout(timeout);
      return _SocksHttpSession._(
        raw: raw,
        rawChannel: rawChannel,
        secure: secure,
        secureChannel: secureChannel,
      );
    } catch (_) {
      await secureChannel?.subscription.cancel();
      final s = secure;
      if (s != null) {
        try {
          s.shutdown(SocketDirection.both);
        } catch (_) {}
        await s.close();
      } else {
        if (!transferred) await rawChannel.subscription.cancel();
        try {
          raw.shutdown(SocketDirection.both);
        } catch (_) {}
        await raw.close();
      }
      rethrow;
    }
  }

  Future<void> close() async {
    await secureChannel?.subscription.cancel();
    if (secure != null) {
      try {
        secure!.shutdown(SocketDirection.both);
      } catch (_) {}
      await secure!.close();
    } else {
      await rawChannel.subscription.cancel();
      try {
        raw.shutdown(SocketDirection.both);
      } catch (_) {}
      await raw.close();
    }
  }
}

/// Times an HTTP/HTTPS probe through SOCKS5, up to the first response byte.
///
/// When [attempts] > 1 (default in [LatencyTester]), keeps the HTTP/1.1
/// connection alive across attempts — matching Throne, Clash, and v2rayN — so
/// attempt 2+ measures warm single-RTT tunnel latency instead of repeating the
/// cold TCP + TLS/Reality handshake. Returns the fastest successful attempt.
Future<int> socksPing(
  int port, {
  Duration timeout = const Duration(seconds: 8),
  String url = kDefaultProbeUrl,
  String proxyHost = '127.0.0.1',
  int attempts = 1,
  bool Function()? isCancelled,
}) async {
  final target = _parseProbeUrl(url);
  final hostBytes = utf8.encode(target.host);
  if (hostBytes.length > 255) {
    throw FormatException('Probe host is too long: ${target.host}');
  }
  final totalAttempts = attempts < 1 ? 1 : attempts;

  _SocksHttpSession? session;
  int? best;
  Object? lastError;

  Future<void> dropSession() async {
    final s = session;
    session = null;
    if (s != null) await s.close();
  }

  try {
    for (var i = 0; i < totalAttempts; i++) {
      if (isCancelled?.call() == true) break;
      final hasMore = i + 1 < totalAttempts;
      final reqBytes = _httpProbeRequest(target, keepAlive: hasMore);

      // Warm attempt: reuse the open HTTP/1.1 keep-alive tunnel.
      if (session != null) {
        try {
          final watch = Stopwatch()..start();
          final result = await () async {
            await session!.activeChannel.writeAll(reqBytes);
            return _readHttpProbeResponse(
              session!.activeChannel,
              watch,
              drainForReuse: hasMore,
            );
          }().timeout(timeout);
          if (best == null || result.ms < best) best = result.ms;
          if (!result.canReuse) await dropSession();
          continue;
        } catch (error) {
          lastError = error;
          await dropSession();
          // Fall through to a fresh cold connection for this attempt.
        }
      }

      // Cold attempt: establish SOCKS5 (+ TLS) and issue the HTTP request.
      if (isCancelled?.call() == true) break;
      try {
        final watch = Stopwatch()..start();
        final result = await () async {
          session = await _SocksHttpSession.open(
            proxyHost: proxyHost,
            port: port,
            target: target,
            hostBytes: hostBytes,
            timeout: timeout,
          );
          await session!.activeChannel.writeAll(reqBytes);
          return _readHttpProbeResponse(
            session!.activeChannel,
            watch,
            drainForReuse: hasMore,
          );
        }().timeout(timeout);
        if (best == null || result.ms < best) best = result.ms;
        if (!result.canReuse) await dropSession();
      } catch (error) {
        lastError = error;
        await dropSession();
      }
    }
  } finally {
    await dropSession();
  }

  if (best != null) return best;
  throw lastError ?? const SocketException('No reply through proxy');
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
      return await socksPing(
        port,
        timeout: timeout,
        url: url,
        attempts: attempts,
        isCancelled: () => _closed,
      );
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
              try {
                final ms = await socksPing(
                  entry.port,
                  timeout: timeout,
                  url: url,
                  attempts: attempts,
                  isCancelled: () => _closed,
                );
                if (!_closed) onResult(entry.server, ms, null);
              } catch (e) {
                if (!_closed) onResult(entry.server, null, e);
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
