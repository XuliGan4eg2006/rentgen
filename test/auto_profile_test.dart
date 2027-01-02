import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/android_core.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/state/storage.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/home/bottom_row.dart';
import 'package:rentgen/ui/home/server_menu.dart';
import 'package:rentgen/ui/servers/servers_screen.dart';

import 'support/fake_core.dart';

Map<String, dynamic> _vless(String host) => {
  'protocol': 'vless',
  'settings': {
    'vnext': [
      {'address': host, 'port': 443},
    ],
  },
  'streamSettings': {'network': 'tcp', 'security': 'reality'},
};

Server _srv(
  String id,
  String name, {
  int? pingMs,
  bool pingFailed = false,
  String host = '1.1.1.1',
}) => Server(
  id: id,
  name: name,
  kind: ServerKind.link,
  config: _vless(host),
  pingMs: pingMs,
  pingFailed: pingFailed,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  group('Auto (Fastest) profile controller logic', () {
    test('defaults to Auto on first import and resolves fastest reachable server', () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('rentgen-auto-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();

      // Fresh import defaults to Auto.
      final app1 = AppController(
        core: FakeCore(),
        settings: SettingsStore(),
        paths: paths,
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      await app1.init();
      app1.importText(
        'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#Node-A\n'
        'vless://00000000-0000-4000-8000-000000000002@2.2.2.2:443#Node-B',
      );
      expect(app1.isAutoSelected, isTrue);
      // Without pings yet, falls back to first server.
      expect(app1.selected?.id, app1.servers.first.id);
      await app1.shutdown();
      app1.dispose();

      // State with pings and selectedId == null defaults to Auto & picks lowest ping,
      // ignoring pingFailed servers.
      await Storage(paths.stateFile).flush(
        StoredState(
          servers: [
            _srv('dead', 'Dead Node', pingMs: 5, pingFailed: true),
            _srv('slow', 'Slow Node', pingMs: 190),
            _srv('fast', 'Fast Node', pingMs: 28),
            _srv('unpinged', 'Unpinged Node'),
          ],
        ),
      );
      final app2 = AppController(
        core: FakeCore(),
        settings: SettingsStore(),
        paths: paths,
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(() async {
        await app2.shutdown();
        app2.dispose();
      });
      await app2.init();

      expect(app2.isAutoSelected, isTrue);
      expect(app2.fastestServer?.id, 'fast');
      expect(app2.selected?.id, 'fast');
    });

    test('switching between manual and Auto persists and avoids redundant reconnects', () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('rentgen-auto-sw-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();

      await Storage(paths.stateFile).flush(
        StoredState(
          servers: [
            _srv('slow', 'Slow', pingMs: 160),
            _srv('fast', 'Fast', pingMs: 32),
          ],
        ),
      );

      final core = FakeCore();
      final app = AppController(
        core: core,
        settings: SettingsStore(),
        paths: paths,
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      await app.init();

      // Connect in Auto -> connects to 'fast'.
      await app.connect();
      expect(app.isConnected, isTrue);
      expect(app.isAutoSelected, isTrue);
      expect(app.selected?.id, 'fast');
      expect(core.startCount, 1);

      // Pinning the already-running server manually keeps tunnel uninterrupted.
      await app.selectServer('fast');
      expect(app.isAutoSelected, isFalse);
      expect(app.selected?.id, 'fast');
      expect(core.startCount, 1);

      // Switching to a slower server reconnects.
      await app.selectServer('slow');
      expect(app.isAutoSelected, isFalse);
      expect(app.selected?.id, 'slow');
      expect(core.startCount, 2);

      // Switching back to Auto reconnects to 'fast'.
      await app.selectAuto();
      expect(app.isAutoSelected, isTrue);
      expect(app.selected?.id, 'fast');
      expect(core.startCount, 3);

      // Switching back to Auto again is a no-op.
      await app.selectAuto();
      expect(core.startCount, 3);

      await app.shutdown();
      app.dispose();

      // Persists Auto selection across restart.
      final appReloaded = AppController(
        core: FakeCore(),
        settings: SettingsStore(),
        paths: paths,
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(() async {
        await appReloaded.shutdown();
        appReloaded.dispose();
      });
      await appReloaded.init();
      expect(appReloaded.isAutoSelected, isTrue);
      expect(appReloaded.selected?.id, 'fast');
    });

    test('latency test while connected in Auto switches to newly discovered fastest server', () async {
      const channel = MethodChannel('rentgen/android_vpn');
      var running = false;
      var starts = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'start':
                starts++;
                running = true;
                return null;
              case 'stop':
                running = false;
                return null;
              case 'status':
                return {'running': running, 'starting': false};
              case 'logs':
                return '';
              case 'pingBatch':
                return jsonEncode({
                  'success': true,
                  'data': {
                    'results': [
                      {'success': true, 'delay': 185},
                      {'success': true, 'delay': 24},
                    ],
                  },
                });
              default:
                return null;
            }
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      SharedPreferences.setMockInitialValues({});
      final app = AppController(
        core: AndroidXrayCore(channel: channel),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(app.dispose);
      await app.init();

      app.importText(
        'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#SlowNode\n'
        'vless://00000000-0000-4000-8000-000000000002@2.2.2.2:443#FastNode',
      );
      final slowId = app.servers[0].id;
      final fastId = app.servers[1].id;

      await app.connect();
      expect(app.isAutoSelected, isTrue);
      expect(app.selected?.id, slowId);
      expect(starts, 1);

      // Running latency test discovers FastNode (24ms vs 185ms) -> Auto switches!
      await app.testLatency();
      expect(app.isAutoSelected, isTrue);
      expect(app.isConnected, isTrue);
      expect(app.selected?.id, fastId);
      expect(starts, 2);
    });
  });

  group('Auto (Fastest) profile UI', () {
    testWidgets('ServerPicker, ServerMenu, Quick Servers, and ServersScreen support Auto', (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Directory root;
      late AppController app;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('rentgen-auto-ui-');
        AppPaths.overrideForTests(root);
        final paths = await AppPaths.get();
        await Storage(paths.stateFile).flush(
          StoredState(
            // No stored selectedId -> Auto selected by default.
            servers: [
              _srv('slow', '🇩🇪 Frankfurt', pingMs: 140, host: 'de.example.test'),
              _srv('fast', '🇳🇱 Amsterdam', pingMs: 26, host: 'nl.example.test'),
            ],
          ),
        );
        app = AppController(
          core: FakeCore(),
          settings: SettingsStore(),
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
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: ListenableBuilder(
                    listenable: app,
                    builder: (context, _) => BottomRow(app: app),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        Finder inPicker(Finder f) =>
            find.descendant(of: find.byType(ServerPicker), matching: f);
        expect(app.isAutoSelected, isTrue);
        expect(inPicker(find.text('Auto — Fastest')), findsOneWidget);
        expect(
          inPicker(find.text('Via Amsterdam · VLESS · TCP · Reality')),
          findsOneWidget,
        );
        expect(inPicker(find.text('Fastest of 2 servers')), findsOneWidget);
        expect(find.text('AUTO · Amsterdam'), findsOneWidget);

        // Open ServerMenu -> Auto row is pinned at top; select Frankfurt manually.
        await tester.tap(find.byType(ServerPicker));
        await tester.pumpAndSettle();
        expect(find.byType(ServerMenu), findsOneWidget);
        expect(find.byKey(const Key('server-menu-auto')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('slow')));
        await tester.pumpAndSettle();
        expect(app.isAutoSelected, isFalse);
        expect(app.selected?.id, 'slow');
        expect(inPicker(find.text('Frankfurt')), findsOneWidget);

        // Reopen menu and select Auto again.
        await tester.tap(find.byType(ServerPicker));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('server-menu-auto')));
        await tester.pumpAndSettle();
        expect(app.isAutoSelected, isTrue);
        expect(app.selected?.id, 'fast');
        expect(inPicker(find.text('Auto — Fastest')), findsOneWidget);

        // ServersScreen also shows the Auto profile banner and can activate Auto.
        await tester.runAsync(() => app.selectServer('slow'));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(body: ServersScreen(app: app)),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('servers-auto-profile')), findsOneWidget);
        expect(find.text('Use Auto'), findsOneWidget);

        await tester.tap(find.text('Use Auto'));
        await tester.pumpAndSettle();
        expect(app.isAutoSelected, isTrue);
        expect(app.selected?.id, 'fast');
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await app.shutdown();
          app.dispose();
          await root.delete(recursive: true);
        });
      }
    });
  });
}
