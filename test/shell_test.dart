import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/state/storage.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/shell/app_shell.dart';
import 'package:rentgen/ui/shell/sidebar.dart';

import 'support/fake_core.dart';

void main() {
  testWidgets('sidebar shows the connection status on every page', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    late Directory root;
    late AppController app;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('rentgen-shell-');
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();
      // Present, so connecting does not try to download the real core.
      await paths.coreDir.create(recursive: true);
      await File(paths.xrayBinary).writeAsString('not really xray');
      await Storage(paths.stateFile).flush(
        StoredState(
          selectedId: 'a',
          // Not due, so nothing is fetched while the test runs.
          subscriptions: [
            Subscription(
              id: 's1',
              name: 'My sub',
              url: 'https://example.test/sub',
              updatedAt: DateTime.now(),
            ),
          ],
          servers: [
            Server(
              id: 'a',
              name: 'Amsterdam',
              kind: ServerKind.link,
              config: {'protocol': 'freedom'},
              subscriptionId: 's1',
            ),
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
          home: AppShell(app: app),
        ),
      );
      await tester.pumpAndSettle();

      final card = find.byKey(const Key('sidebar-status'));
      final watchdog = find.byKey(const Key('sidebar-watchdog'));
      Finder says(String text) =>
          find.descendant(of: card, matching: find.text(text));
      expect(card, findsOneWidget);
      expect(says('Not connected'), findsOneWidget);
      expect(says('Amsterdam'), findsOneWidget);
      // The subscription card that used to sit here is gone. (The name of
      // the subscription may still show on Home, as the picker's source line.)
      Finder inSidebar(Finder finder) =>
          find.descendant(of: find.byType(Sidebar), matching: finder);
      expect(inSidebar(find.text('My sub')), findsNothing);
      // Nor does Home keep a card of its own: both blocks are the sidebar's.
      expect(find.textContaining('Click Connect'), findsNothing);

      for (final section in ['Home', 'Servers', 'Logs', 'Settings']) {
        await tester.tap(find.text(section).first);
        await tester.pumpAndSettle();
        expect(
          inSidebar(find.text('My sub')),
          findsNothing,
          reason: 'on $section',
        );
        expect(card, findsOneWidget, reason: 'on $section');
        expect(says('Not connected'), findsOneWidget, reason: 'on $section');
        expect(says('Amsterdam'), findsOneWidget, reason: 'on $section');
        // The connection block exists once in the whole app: the sidebar.
        expect(
          find.text('Not connected'),
          findsOneWidget,
          reason: 'on $section',
        );
        expect(watchdog, findsOneWidget, reason: 'on $section');
        expect(
          find.text('Watchdog · Idle'),
          findsOneWidget,
          reason: 'on $section',
        );
      }

      // Connecting is reflected in the sidebar from whichever page is open.
      await tester.tap(find.text('Logs').first);
      await tester.pumpAndSettle();
      await tester.runAsync(app.connect);
      await tester.pumpAndSettle();
      expect(says('Connected'), findsOneWidget);
      expect(
        find.descendant(
          of: card,
          matching: find.textContaining(RegExp(r'^00:00:0\d$')),
        ),
        findsOneWidget,
      );

      // Back on Home the block is still the sidebar's alone: the page's own
      // card no longer repeats it, and the exit IP is shown here.
      app.exitIp = '203.0.113.7';
      await tester.tap(find.text('Home').first);
      // The map keeps animating while connected, so the page never settles.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Connected'), findsOneWidget);
      expect(says('IP 203.0.113.7'), findsOneWidget);
    } finally {
      // Ends the session clock, so no timer is left running.
      await tester.runAsync(app.disconnect);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await app.shutdown();
        app.dispose();
        await root.delete(recursive: true);
      });
    }
  });
}
