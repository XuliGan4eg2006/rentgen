import 'dart:io';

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
}
