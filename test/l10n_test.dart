import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/l10n/app_strings.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/state/storage.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/shell/app_shell.dart';

import 'support/fake_core.dart';

void main() {
  tearDown(() => L10n.setLanguage(AppLanguage.en));

  test('AppLanguage.parse handles codes, native names, and invalid fallback', () {
    expect(AppLanguage.parse('en'), AppLanguage.en);
    expect(AppLanguage.parse('English'), AppLanguage.en);
    expect(AppLanguage.parse('ru'), AppLanguage.ru);
    expect(AppLanguage.parse('Русский'), AppLanguage.ru);
    expect(AppLanguage.parse('russian'), AppLanguage.ru);
    expect(AppLanguage.parse('zh'), AppLanguage.zh);
    expect(AppLanguage.parse('zh-CN'), AppLanguage.zh);
    expect(AppLanguage.parse('中文'), AppLanguage.zh);
    expect(AppLanguage.parse('Chinese'), AppLanguage.zh);
    expect(AppLanguage.parse(null), AppLanguage.en);
    expect(AppLanguage.parse('unknown'), AppLanguage.en);
  });

  test('SettingsStore persists and restores selected language', () async {
    SharedPreferences.setMockInitialValues({});
    final store1 = SettingsStore();
    await store1.load();
    expect(store1.language, AppLanguage.en);

    store1.update((s) => s.language = AppLanguage.ru);
    expect(L10n.current, AppLanguage.ru);
    expect(ConnectionMode.systemProxy.label, 'Системный прокси');

    final store2 = SettingsStore();
    await store2.load();
    expect(store2.language, AppLanguage.ru);

    store2.update((s) => s.language = AppLanguage.zh);
    expect(L10n.current, AppLanguage.zh);
    expect(ConnectionMode.systemProxy.label, '系统代理');

    final store3 = SettingsStore();
    await store3.load();
    expect(store3.language, AppLanguage.zh);
  });

  testWidgets(
    'selecting Russian and Chinese in Settings updates the entire app live',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Directory root;
      late AppController app;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('rentgen-l10n-');
        AppPaths.overrideForTests(root);
        final paths = await AppPaths.get();
        await Storage(paths.stateFile).flush(
          StoredState(
            servers: [
              Server(
                id: 's1',
                name: '🇳🇱 Amsterdam',
                kind: ServerKind.link,
                config: {
                  'protocol': 'vless',
                  'settings': {
                    'vnext': [
                      {'address': '1.2.3.4', 'port': 443},
                    ],
                  },
                  'streamSettings': {'network': 'tcp', 'security': 'reality'},
                },
                pingMs: 32,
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

      tester.view.physicalSize = const Size(1280, 800);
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

        // Starts in English with Auto profile selected by default.
        expect(find.text('Home'), findsOneWidget);
        expect(find.text('Auto — Fastest'), findsOneWidget);
        expect(find.text('Connect'), findsOneWidget);

        // Open Settings and switch language to Russian.
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(find.text('Language'), findsOneWidget);

        await tester.ensureVisible(find.text('English'));
        await tester.tap(find.text('English'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Русский'));
        await tester.pumpAndSettle();

        expect(app.settings.language, AppLanguage.ru);
        expect(find.text('Настройки'), findsWidgets);
        expect(find.text('Язык'), findsOneWidget);
        expect(find.text('Главная'), findsOneWidget);
        expect(find.text('Серверы'), findsOneWidget);
        expect(find.text('Журнал'), findsOneWidget);

        // Navigate back to Home -> Russian strings active.
        await tester.tap(find.text('Главная'));
        await tester.pumpAndSettle();
        expect(find.text('Авто — Самый быстрый'), findsOneWidget);
        expect(find.text('Подключиться'), findsOneWidget);

        // Switch to Chinese from Settings.
        await tester.tap(find.text('Настройки'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Русский'));
        await tester.tap(find.text('Русский'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('中文'));
        await tester.pumpAndSettle();

        expect(app.settings.language, AppLanguage.zh);
        expect(find.text('设置'), findsWidgets);
        expect(find.text('语言'), findsOneWidget);
        expect(find.text('主页'), findsOneWidget);
        expect(find.text('服务器'), findsOneWidget);
        expect(find.text('日志'), findsOneWidget);

        // Navigate back to Home -> Chinese strings active.
        await tester.tap(find.text('主页'));
        await tester.pumpAndSettle();
        expect(find.text('自动 — 最快'), findsOneWidget);
        expect(find.text('连接'), findsOneWidget);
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
