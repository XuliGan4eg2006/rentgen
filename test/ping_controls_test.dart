import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/latency.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/models/server_sort.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/state/storage.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/home/bottom_row.dart';
import 'package:rentgen/ui/home/server_menu.dart';
import 'package:rentgen/ui/servers/servers_screen.dart';

Server profile(String id, {int? ms, bool failed = false}) => Server(
  id: id,
  name: id,
  kind: ServerKind.link,
  config: {'protocol': 'freedom'},
  pingMs: ms,
  pingFailed: failed,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'latency sorting is stable and puts missing and failed results last',
    () {
      final servers = [
        profile('unknown'),
        profile('slow', ms: 200),
        profile('failed', failed: true),
        profile('fast', ms: 20),
        profile('tie', ms: 20),
      ];
      expect(ServerSort.fastest.apply(servers).map((s) => s.id), [
        'fast',
        'tie',
        'slow',
        'unknown',
        'failed',
      ]);
      expect(ServerSort.slowest.apply(servers).map((s) => s.id), [
        'slow',
        'fast',
        'tie',
        'unknown',
        'failed',
      ]);
      expect(ServerSort.original.apply(servers), servers);
    },
  );

  testWidgets(
    'home config selector sorts by latency fastest first by default',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Directory root;
      late AppController app;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('rentgen-picker-');
        AppPaths.overrideForTests(root);
        final paths = await AppPaths.get();
        await Storage(paths.stateFile).flush(
          StoredState(
            selectedId: 'alpha',
            servers: [
              profile('alpha', ms: 240),
              profile('bravo'),
              profile('charlie', failed: true),
              profile('delta', ms: 35),
              profile('echo', ms: 90),
            ],
          ),
        );
        app = AppController(
          paths: paths,
          logs: LogStore(persist: false),
          enableSystemIntegration: false,
        );
        await app.init();
      });

      try {
        tester.view.physicalSize = const Size(1200, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: BottomRow(app: app),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(ServerPicker));
        await tester.pumpAndSettle();

        expect(find.byType(ServerMenu), findsOneWidget);
        expect(find.text(ServerSort.fastest.label), findsOneWidget);

        List<String> displayedOrder() {
          const ids = ['alpha', 'bravo', 'charlie', 'delta', 'echo'];
          final entries = [
            for (final id in ids)
              (id, tester.getTopLeft(find.byKey(ValueKey(id))).dy),
          ]..sort((a, b) => a.$2.compareTo(b.$2));
          return [for (final entry in entries) entry.$1];
        }

        expect(displayedOrder(), [
          'delta',
          'echo',
          'alpha',
          'bravo',
          'charlie',
        ]);

        await tester.tap(find.text(ServerSort.fastest.label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(ServerSort.original.label));
        await tester.pumpAndSettle();

        expect(displayedOrder(), [
          'alpha',
          'bravo',
          'charlie',
          'delta',
          'echo',
        ]);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await app.shutdown();
          app.dispose();
          await root.delete(recursive: true);
        });
      }
    },
  );

  test(
    'ping preferences persist and invalid saved values are bounded',
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsStore();
      await settings.load();
      expect(
        [
          settings.pingConcurrency,
          settings.pingTimeoutSeconds,
          settings.pingAttempts,
        ],
        [4, 8, 2],
      );
      settings.update((s) {
        s.pingConcurrency = 7;
        s.pingTimeoutSeconds = 12;
        s.pingAttempts = 3;
        s.defaultServerSort = ServerSort.slowest;
      });
      final restored = SettingsStore();
      await restored.load();
      expect(
        [
          restored.pingConcurrency,
          restored.pingTimeoutSeconds,
          restored.pingAttempts,
          restored.defaultServerSort,
        ],
        [7, 12, 3, ServerSort.slowest],
      );
      SharedPreferences.setMockInitialValues({
        'pingConcurrency': 0,
        'pingTimeoutSeconds': 999,
        'pingAttempts': -1,
      });
      final invalid = SettingsStore();
      await invalid.load();
      expect(
        [
          invalid.pingConcurrency,
          invalid.pingTimeoutSeconds,
          invalid.pingAttempts,
        ],
        [1, 60, 1],
      );
      settings.dispose();
      restored.dispose();
      invalid.dispose();
    },
  );

  test('request timeout closes a stalled SOCKS connection', () async {
    final listener = await ServerSocket.bind('127.0.0.1', 0);
    final closed = Completer<void>();
    listener.listen((socket) {
      socket.listen(
        (_) {},
        onDone: () {
          socket.destroy();
          closed.complete();
        },
      );
    });
    try {
      await expectLater(
        socksPing(listener.port, timeout: const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
      await closed.future.timeout(const Duration(seconds: 2));
    } finally {
      await listener.close();
    }
  });

  test('stop cancels active and queued probes, cleans files and permits another run', () async {
    final root = await Directory.systemTemp.createTemp('rentgen-cancel-');
    AppPaths.overrideForTests(root);
    final paths = await AppPaths.get();
    await paths.coreDir.create();
    // A core that starts but never opens a listener exercises startup cancellation.
    await File(paths.xrayBinary).writeAsString(
      '#!/bin/sh\necho started >> "\$0.started"\nexec sleep 60\n',
    );
    await Process.run('chmod', ['700', paths.xrayBinary]);
    final settings = SettingsStore()
      ..pingConcurrency = 2
      ..pingTimeoutSeconds = 60;
    final app = AppController(
      paths: paths,
      settings: settings,
      logs: LogStore(persist: false),
      enableSystemIntegration: false,
    );
    Future<void> waitForStarts(int count) async {
      final marker = File('${paths.xrayBinary}.started');
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!await marker.exists() ||
          (await marker.readAsLines()).length < count) {
        if (DateTime.now().isAfter(deadline)) {
          fail('Probe processes did not start');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    try {
      for (var i = 0; i < 3; i++) {
        app.importText(
          'vless://00000000-0000-4000-8000-000000000001@127.0.0.1:${10000 + i}#test$i',
        );
      }
      expect(app.servers.length, 3);
      final first = app.testLatency();
      await waitForStarts(2);
      expect(
        app.servers
            .where((s) => app.pingStatus(s.id) == PingStatus.testing)
            .length,
        2,
      );
      expect(
        app.servers
            .where((s) => app.pingStatus(s.id) == PingStatus.queued)
            .length,
        1,
      );
      await app.stopLatency().timeout(const Duration(seconds: 5));
      await first;
      expect(app.testingLatency, isFalse);
      expect(app.latencyCompleted, 0);
      expect(
        app.servers.every(
          (s) => !s.pingFailed && app.pingStatus(s.id) == PingStatus.idle,
        ),
        isTrue,
      );
      expect(await paths.runDir.list().toList(), isEmpty);
      settings.update((s) => s.pingConcurrency = 1);
      final second = app.testLatency();
      await waitForStarts(3);
      expect(
        app.servers
            .where((s) => app.pingStatus(s.id) == PingStatus.testing)
            .length,
        1,
      );
      await app.stopLatency();
      await second;
      expect(await paths.runDir.list().toList(), isEmpty);
    } finally {
      await app.shutdown();
      app.dispose();
      await root.delete(recursive: true);
    }
  }, skip: Platform.isWindows ? 'Uses a POSIX fake core' : false);

  testWidgets(
    'Servers screen uses defaultServerSort (latency fastest first by default)',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Directory root;
      late AppController app;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('rentgen-default-sort-');
        AppPaths.overrideForTests(root);
        final paths = await AppPaths.get();
        await Storage(paths.stateFile).flush(
          StoredState(
            selectedId: 'a',
            servers: [
              Server(
                id: 'a',
                name: 'Alpha',
                kind: ServerKind.link,
                config: {'protocol': 'vless'},
                pingMs: 200,
              ),
              Server(
                id: 'b',
                name: 'Beta',
                kind: ServerKind.link,
                config: {'protocol': 'vless'},
                pingMs: 40,
              ),
            ],
          ),
        );
        app = AppController(
          paths: paths,
          logs: LogStore(persist: false),
          enableSystemIntegration: false,
        );
        await app.init();
      });

      tester.view.physicalSize = const Size(1200, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      try {
        expect(app.settings.defaultServerSort, ServerSort.fastest);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(body: ServersScreen(app: app)),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(ServerSort.fastest.label), findsOneWidget);

        app.settings.update((s) => s.defaultServerSort = ServerSort.original);
        await tester.pumpAndSettle();
        expect(find.text(ServerSort.original.label), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await app.shutdown();
          app.dispose();
          await root.delete(recursive: true);
        });
      }
    },
  );
}
