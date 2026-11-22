import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/latency.dart';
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
}
