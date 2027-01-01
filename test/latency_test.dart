import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/config_builder.dart';
import 'package:rentgen/core/latency.dart';
import 'package:rentgen/core/share_link.dart';
import 'package:rentgen/models/server.dart';

void main() {
  test('probe replaces listeners and preserves routing and balancers', () {
    final original = <String, dynamic>{
      'inbounds': [
        {
          'port': 1080,
          'sniffing': {
            'enabled': true,
            'destOverride': ['fakedns'],
          },
        },
      ],
      'outbounds': [
        {'tag': 'proxy', 'protocol': 'vless'},
      ],
      'routing': {
        'balancers': [
          {
            'tag': 'balance',
            'selector': ['proxy'],
          },
        ],
        'rules': [],
      },
      'metrics': {'listen': '127.0.0.1:9999'},
    };
    final server = Server(
      id: '1',
      name: 'test',
      kind: ServerKind.json,
      config: original,
    );
    final config = buildPingConfig(server, 12345);
    expect(config['routing'], original['routing']);
    expect(config['outbounds'], original['outbounds']);
    expect(config['metrics'], isNull);
    final inbound = (config['inbounds'] as List).single as Map;
    expect(inbound['port'], 12345);
    expect(inbound['listen'], '127.0.0.1');
    expect(
      inbound['sniffing'],
      (original['inbounds'] as List).single['sniffing'],
    );
    expect((original['inbounds'] as List).single['port'], 1080);
  });

  for (final respond in [true, false]) {
    test(
      'SOCKS probe ${respond ? 'waits for HTTP response' : 'rejects a reachable but broken proxy'}',
      () async {
        final server = await ServerSocket.bind('127.0.0.1', 0);
        final done = Completer<void>();
        server.listen((socket) async {
          final input = StreamIterator(socket.expand((bytes) => bytes));
          Future<List<int>> read(int n) async {
            final result = <int>[];
            for (var i = 0; i < n; i++) {
              if (!await input.moveNext()) throw StateError('closed');
              result.add(input.current);
            }
            return result;
          }

          try {
            expect(await read(3), [5, 1, 0]);
            socket.add([5]);
            await socket.flush();
            socket.add([0]);
            final connect = await read(5);
            expect(connect.sublist(0, 4), [5, 1, 0, 3]);
            await read(connect[4] + 2);
            socket.add([5, respond ? 0 : 5, 0, 1, 127, 0, 0, 1, 0, 80]);
            await socket.flush();
            if (respond) {
              var request = '';
              while (!request.endsWith('\r\n\r\n')) {
                request += String.fromCharCode((await read(1)).single);
              }
              expect(request, contains('GET /generate_204 HTTP/1.1'));
              expect(request, contains('Host: cp.cloudflare.com'));
              socket.add('HTTP/1.1 204 No Content\r\n\r\n'.codeUnits);
              await socket.flush();
            }
          } finally {
            socket.destroy();
            await input.cancel();
            done.complete();
          }
        });
        try {
          if (respond) {
            expect(await socksPing(server.port), greaterThanOrEqualTo(1));
          } else {
            await expectLater(
              socksPing(server.port),
              throwsA(isA<SocketException>()),
            );
          }
          await done.future;
        } finally {
          await server.close();
        }
      },
    );
  }

  test('socksPing respects custom URL host, port, path and query', () async {
    final server = await ServerSocket.bind('127.0.0.1', 0);
    final done = Completer<void>();
    server.listen((socket) async {
      final input = StreamIterator(socket.expand((bytes) => bytes));
      Future<List<int>> read(int n) async {
        final result = <int>[];
        for (var i = 0; i < n; i++) {
          if (!await input.moveNext()) throw StateError('closed');
          result.add(input.current);
        }
        return result;
      }

      try {
        expect(await read(3), [5, 1, 0]);
        socket.add([5, 0]);
        await socket.flush();
        final connect = await read(5);
        expect(connect.sublist(0, 4), [5, 1, 0, 3]);
        final hostBytes = await read(connect[4]);
        final portBytes = await read(2);
        expect(String.fromCharCodes(hostBytes), 'example.test');
        expect((portBytes[0] << 8) | portBytes[1], 8080);
        socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 80]);
        await socket.flush();
        var request = '';
        while (!request.endsWith('\r\n\r\n')) {
          request += String.fromCharCode((await read(1)).single);
        }
        expect(request, contains('GET /health?ok=1 HTTP/1.1'));
        expect(request, contains('Host: example.test:8080'));
        socket.add('HTTP/1.1 204 No Content\r\n\r\n'.codeUnits);
        await socket.flush();
      } finally {
        socket.destroy();
        await input.cancel();
        done.complete();
      }
    });
    try {
      expect(
        await socksPing(
          server.port,
          url: 'http://example.test:8080/health?ok=1',
        ),
        greaterThanOrEqualTo(1),
      );
      await done.future;
    } finally {
      await server.close();
    }
  });

  test(
    'socksPing reuses HTTP/1.1 keep-alive across attempts for warm 1-RTT latency',
    () async {
      final server = await ServerSocket.bind('127.0.0.1', 0);
      var connections = 0;
      var requests = 0;
      final receivedHeaders = <String>[];

      server.listen((socket) async {
        connections++;
        final input = StreamIterator(socket.expand((bytes) => bytes));
        Future<List<int>> read(int count) async {
          final out = <int>[];
          for (var i = 0; i < count; i++) {
            if (!await input.moveNext()) throw const SocketException('closed');
            out.add(input.current);
          }
          return out;
        }

        try {
          // Simulate slow cold proxy handshake (120 ms) on initial connect only.
          await read(3);
          socket.add([5, 0]);
          await socket.flush();
          final connect = await read(5);
          await read(connect[4] + 2);
          await Future<void>.delayed(const Duration(milliseconds: 120));
          socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 80]);
          await socket.flush();

          // Handle multiple HTTP/1.1 keep-alive requests on the same socket.
          while (true) {
            var req = '';
            while (!req.endsWith('\r\n\r\n')) {
              req += String.fromCharCode((await read(1)).single);
            }
            requests++;
            receivedHeaders.add(req);
            if (requests == 1) {
              // 200 OK with Content-Length body to verify body draining too.
              socket.add(
                'HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nok'
                    .codeUnits,
              );
            } else {
              socket.add('HTTP/1.1 204 No Content\r\n\r\n'.codeUnits);
            }
            await socket.flush();
            if (req.toLowerCase().contains('connection: close')) break;
          }
        } catch (_) {
          // Expected when client closes socket after final attempt.
        } finally {
          socket.destroy();
          await input.cancel();
        }
      });

      try {
        final ms = await socksPing(server.port, attempts: 2);
        // Only ONE SOCKS5/TCP connection was opened for 2 HTTP requests, and
        // the reported latency reflects the warm 1-RTT second request (< 80 ms)
        // rather than the 120 ms+ cold handshake.
        expect(connections, 1);
        expect(requests, 2);
        expect(receivedHeaders[0].toLowerCase(), contains('connection: keep-alive'));
        expect(receivedHeaders[1].toLowerCase(), contains('connection: close'));
        expect(ms, lessThan(80));
      } finally {
        await server.close();
      }
    },
  );

  test(
    'socksPing falls back cleanly to a fresh socket when server closes keep-alive',
    () async {
      final server = await ServerSocket.bind('127.0.0.1', 0);
      var connections = 0;

      server.listen((socket) async {
        connections++;
        final input = StreamIterator(socket.expand((bytes) => bytes));
        Future<List<int>> read(int count) async {
          final out = <int>[];
          for (var i = 0; i < count; i++) {
            if (!await input.moveNext()) throw const SocketException('closed');
            out.add(input.current);
          }
          return out;
        }

        try {
          await read(3);
          socket.add([5, 0]);
          await socket.flush();
          final connect = await read(5);
          await read(connect[4] + 2);
          socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 80]);
          await socket.flush();
          var req = '';
          while (!req.endsWith('\r\n\r\n')) {
            req += String.fromCharCode((await read(1)).single);
          }
          // Explicitly decline keep-alive and close immediately.
          socket.add(
            'HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n'.codeUnits,
          );
          await socket.flush();
        } finally {
          socket.destroy();
          await input.cancel();
        }
      });

      try {
        final ms = await socksPing(server.port, attempts: 2);
        expect(ms, greaterThanOrEqualTo(1));
        expect(connections, 2);
      } finally {
        await server.close();
      }
    },
  );

  test(
    'directPing times a direct HTTP response and fails on empty close',
    () async {
      final server = await ServerSocket.bind('127.0.0.1', 0);
      var shouldRespond = true;
      server.listen((socket) async {
        final input = StreamIterator(socket.expand((bytes) => bytes));
        try {
          var req = '';
          while (!req.endsWith('\r\n\r\n') && await input.moveNext()) {
            req += String.fromCharCode(input.current);
          }
          if (shouldRespond) {
            expect(req, contains('GET /check HTTP/1.1'));
            socket.add('HTTP/1.1 204 No Content\r\n\r\n'.codeUnits);
            await socket.flush();
          }
        } finally {
          socket.destroy();
          await input.cancel();
        }
      });
      try {
        final url = 'http://127.0.0.1:${server.port}/check';
        expect(await directPing(url), greaterThanOrEqualTo(1));
        shouldRespond = false;
        await expectLater(directPing(url), throwsA(isA<SocketException>()));
        expect(isValidProbeUrl(url), isTrue);
        expect(
          isValidProbeUrl('https://cp.cloudflare.com/generate_204'),
          isTrue,
        );
        expect(isValidProbeUrl('ftp://example.com'), isFalse);
        expect(isValidProbeUrl('not a url'), isFalse);
      } finally {
        await server.close();
      }
    },
  );

  test('normalizeXrayConfig flattens legacy vnext/servers for Xray 26.12+', () {
    final cfg = <String, dynamic>{
      'outbounds': [
        {
          'tag': 'vless-1',
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': '1.2.3.4',
                'port': 443,
                'users': [
                  {'id': 'uuid-1', 'encryption': 'none', 'flow': 'xtls-rprx-vision'},
                ],
              },
            ],
          },
        },
        {
          'tag': 'vmess-1',
          'protocol': 'vmess',
          'settings': {
            'vnext': [
              {
                'address': '2.3.4.5',
                'port': 8443,
                'users': [
                  {'id': 'uuid-2', 'alterId': 0, 'security': 'auto'},
                ],
              },
            ],
          },
        },
        {
          'tag': 'trojan-1',
          'protocol': 'trojan',
          'settings': {
            'servers': [
              {'address': '3.4.5.6', 'port': 443, 'password': 'pw'},
            ],
          },
        },
        {
          'tag': 'ss-1',
          'protocol': 'shadowsocks',
          'settings': {
            'servers': [
              {
                'address': '4.5.6.7',
                'port': 8388,
                'method': 'aes-128-gcm',
                'password': 'secret',
              },
            ],
          },
        },
        {
          'tag': 'socks-1',
          'protocol': 'socks',
          'settings': {
            'servers': [
              {
                'address': '127.0.0.1',
                'port': 1080,
                'users': [
                  {'user': 'u', 'pass': 'p'},
                ],
              },
            ],
          },
        },
      ],
    };

    normalizeXrayConfig(cfg);
    final obs = (cfg['outbounds'] as List).cast<Map>();
    expect(obs[0]['settings'], {
      'address': '1.2.3.4',
      'port': 443,
      'id': 'uuid-1',
      'encryption': 'none',
      'flow': 'xtls-rprx-vision',
    });
    expect(obs[1]['settings'], {
      'address': '2.3.4.5',
      'port': 8443,
      'id': 'uuid-2',
      'alterId': 0,
      'security': 'auto',
    });
    expect(obs[2]['settings'], {
      'address': '3.4.5.6',
      'port': 443,
      'password': 'pw',
    });
    expect(obs[3]['settings'], {
      'address': '4.5.6.7',
      'port': 8388,
      'method': 'aes-128-gcm',
      'password': 'secret',
    });
    expect(obs[4]['settings'], {
      'address': '127.0.0.1',
      'port': 1080,
      'user': 'u',
      'pass': 'p',
    });
  });

  test('buildPingConfig preserves port-0 loopback inbounds and flattens vnext', () {
    final server = Server(
      id: 'loop',
      name: 'Tiered',
      kind: ServerKind.json,
      config: {
        'inbounds': [
          {'tag': 'socks', 'protocol': 'socks', 'port': 10808},
          {'tag': 'http', 'protocol': 'http', 'port': 10809},
          {'tag': 'lo-in-1', 'protocol': 'dokodemo-door', 'port': 0},
        ],
        'outbounds': [
          {
            'tag': 'node',
            'protocol': 'vless',
            'settings': {
              'vnext': [
                {
                  'address': 'example.com',
                  'port': 443,
                  'users': [
                    {'id': 'abc', 'encryption': 'none'},
                  ],
                },
              ],
            },
          },
          {'tag': 'lo-out-1', 'protocol': 'loopback', 'settings': {'inboundTag': 'lo-in-1'}},
        ],
      },
    );
    final cfg = buildPingConfig(server, 45678);
    final inbounds = (cfg['inbounds'] as List).cast<Map>();
    expect(inbounds.map((i) => i['tag']), ['socks', 'lo-in-1']);
    final ob = ((cfg['outbounds'] as List).first as Map)['settings'] as Map;
    expect(ob.containsKey('vnext'), isFalse);
    expect(ob['address'], 'example.com');
    expect(ob['id'], 'abc');
  });

  test('share link parser emits flat settings and round-trips outboundToLink', () {
    final parsed = parseShareLink(
      'vless://11111111-1111-4111-8111-111111111111@example.com:443?security=tls&type=ws&path=%2Fws#Node',
    );
    final settings = parsed.outbound['settings'] as Map;
    expect(settings.containsKey('vnext'), isFalse);
    expect(settings['address'], 'example.com');
    expect(settings['port'], 443);
    expect(settings['id'], '11111111-1111-4111-8111-111111111111');
    final link = outboundToLink(parsed.outbound, 'Node');
    expect(link, contains('vless://11111111-1111-4111-8111-111111111111@example.com:443'));
  });

  test('xrayProcessEnvironment clears host proxy environment variables', () {
    final env = xrayProcessEnvironment('/tmp/core');
    expect(env['XRAY_LOCATION_ASSET'], '/tmp/core');
    expect(env['HTTP_PROXY'], '');
    expect(env['HTTPS_PROXY'], '');
    expect(env['ALL_PROXY'], '');
    expect(env['http_proxy'], '');
    expect(env['https_proxy'], '');
    expect(env['all_proxy'], '');
    expect(env['NO_PROXY'], '*');
  });
}
