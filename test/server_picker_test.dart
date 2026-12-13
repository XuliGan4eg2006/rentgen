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
import 'package:rentgen/ui/home/bottom_row.dart';
import 'package:rentgen/ui/widgets/app_icon.dart';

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

Finder _icon(AppIcons icon) =>
    find.byWidgetPredicate((w) => w is AppIcon && w.icon == icon);

void main() {
  testWidgets(
    'server picker shows what the selected config is and where it came from',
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
            selectedId: 'sub',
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
                id: 'sub',
                name: '🇳🇱 Amsterdam',
                kind: ServerKind.link,
                subscriptionId: 's1',
                config: _vless('185.199.110.44'),
              ),
              Server(
                id: 'own',
                name: 'Frankfurt',
                kind: ServerKind.link,
                config: _vless('fra.example.test'),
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

        Finder inPicker(Finder finder) =>
            find.descendant(of: find.byType(ServerPicker), matching: finder);
        // Name, what it is, where it is, and which subscription it came from.
        expect(inPicker(find.text('Amsterdam')), findsOneWidget);
        expect(inPicker(find.text('VLESS · TCP · Reality')), findsOneWidget);
        expect(
          inPicker(find.text('185.199.110.44:443 · Netherlands')),
          findsOneWidget,
        );
        expect(inPicker(find.text('My sub')), findsOneWidget);
        expect(inPicker(_icon(AppIcons.link)), findsOneWidget);

        // A config added by hand says so.
        await tester.runAsync(() => app.selectServer('own'));
        await tester.pump();
        expect(inPicker(find.text('Frankfurt')), findsOneWidget);
        expect(inPicker(find.text('fra.example.test:443')), findsOneWidget);
        expect(inPicker(find.text('Manual')), findsOneWidget);
        expect(inPicker(_icon(AppIcons.edit)), findsOneWidget);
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
