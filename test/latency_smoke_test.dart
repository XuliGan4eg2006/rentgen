import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/latency.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/models/server.dart';

void main() {
  final binary = Platform.environment['RENTGEN_TEST_XRAY'];
  test(
    'installed Xray probe and cleanup',
    () async {
      final root = await Directory.systemTemp.createTemp('rentgen-smoke-');
      await Directory('${root.path}/core').create();
      await Link('${root.path}/core/xray').create(binary!);
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();
      final tester = LatencyTester();
      try {
        final ms = await tester.probe(
          Server(
            id: 'test',
            name: 'test',
            kind: ServerKind.link,
            config: {'protocol': 'freedom'},
          ),
          paths,
        );
        expect(ms, greaterThan(0));
        expect(await paths.runDir.list().toList(), isEmpty);
        await expectLater(
          tester.probe(
            Server(
              id: 'bad',
              name: 'bad',
              kind: ServerKind.link,
              config: {'protocol': 'invalid-protocol'},
            ),
            paths,
          ),
          throwsStateError,
        );
        expect(await paths.runDir.list().toList(), isEmpty);
      } finally {
        await tester.close();
        await root.delete(recursive: true);
      }
    },
    skip: binary == null
        ? 'Set RENTGEN_TEST_XRAY to run the network smoke test'
        : false,
  );
  test(
    'cancel installed Xray during a request',
    () async {
      final root = await Directory.systemTemp.createTemp('rentgen-stop-smoke-');
      await Directory('${root.path}/core').create();
      await Link('${root.path}/core/xray').create(binary!);
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();
      final stalledProxy = await ServerSocket.bind('127.0.0.1', 0);
      final accepted = Completer<void>();
      final sockets = <Socket>[];
      stalledProxy.listen((socket) {
        sockets.add(socket);
        socket.listen((_) {
          if (!accepted.isCompleted) accepted.complete();
        });
      });
      final tester = LatencyTester(
        timeout: const Duration(seconds: 60),
        attempts: 10,
      );
      final probe = tester.probe(
        Server(
          id: 'blocked',
          name: 'blocked',
          kind: ServerKind.link,
          config: {
            'protocol': 'socks',
            'settings': {
              'servers': [
                {'address': '127.0.0.1', 'port': stalledProxy.port},
              ],
            },
          },
        ),
        paths,
      );
      var finished = false;
      final result = expectLater(
        probe,
        throwsA(anything),
      ).then((_) => finished = true);
      try {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        var ready = false;
        while (!ready && DateTime.now().isBefore(deadline)) {
          if (await paths.runDir.exists()) {
            final configs = await paths.runDir
                .list(recursive: true)
                .where((f) => f.path.endsWith('config.json'))
                .toList();
            if (configs.isNotEmpty) {
              try {
                final config = jsonDecode(
                  await File(configs.single.path).readAsString(),
                ) as Map;
                final port = (config['inbounds'] as List).single['port'] as int;
                final socket = await Socket.connect(
                  '127.0.0.1',
                  port,
                  timeout: const Duration(milliseconds: 100),
                );
                socket.destroy();
                ready = true;
              } on SocketException {
                /* Still starting. */
              } on FormatException {
                /* Config is being written. */
              }
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(ready, isTrue);
        // Wait until Xray is blocked negotiating with the fake upstream proxy.
        await accepted.future.timeout(const Duration(seconds: 5));
        expect(finished, isFalse, reason: 'Request must still be in progress');
        await tester.close().timeout(const Duration(seconds: 5));
        await result;
        expect(await paths.runDir.list().toList(), isEmpty);
      } finally {
        await tester.close();
        for (final socket in sockets) {
          socket.destroy();
        }
        await stalledProxy.close();
        await root.delete(recursive: true);
      }
    },
    skip: binary == null
        ? 'Set RENTGEN_TEST_XRAY to run the smoke test'
        : false,
  );
}
