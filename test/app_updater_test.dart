import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/app_updater.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/shell/app_shell.dart';

import 'support/fake_core.dart';

void main() {
  test('AppUpdater.currentVersion stays in sync with pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version:\s*([^\s+]+)', multiLine: true).firstMatch(pubspec);
    expect(match, isNotNull);
    expect(AppUpdater.currentVersion, match!.group(1));
  });

  test('AppUpdater.isNewer compares semantic versions and prereleases accurately', () {
    expect(AppUpdater.isNewer('v0.2.0', '0.1.0'), isTrue);
    expect(AppUpdater.isNewer('0.1.1', '0.1.0'), isTrue);
    expect(AppUpdater.isNewer('1.0.0', '0.9.9'), isTrue);
    expect(AppUpdater.isNewer('0.2.0', '0.2.0-beta.1'), isTrue);
    expect(AppUpdater.isNewer('0.2.0-rc.2', '0.2.0-rc.1'), isTrue);

    expect(AppUpdater.isNewer('v0.1.0', '0.1.0'), isFalse);
    expect(AppUpdater.isNewer('0.1.0+5', '0.1.0'), isFalse);
    expect(AppUpdater.isNewer('0.0.9', '0.1.0'), isFalse);
    expect(AppUpdater.isNewer('0.1.0-alpha', '0.1.0'), isFalse);
    expect(AppUpdater.isNewer('invalid', '0.1.0'), isFalse);
  });

  test('AppUpdater.parseReleaseJson parses GitHub release payload and skips drafts', () {
    final rel = AppUpdater.parseReleaseJson('''
    {
      "tag_name": "v0.2.0",
      "html_url": "https://github.com/XuliGan4eg2006/rentgen/releases/tag/v0.2.0",
      "draft": false,
      "prerelease": false
    }
    ''');
    expect(rel, isNotNull);
    expect(rel!.tag, 'v0.2.0');
    expect(rel.version, '0.2.0');
    expect(rel.htmlUrl, endsWith('/releases/tag/v0.2.0'));

    expect(
      AppUpdater.parseReleaseJson('{"tag_name":"v0.2.0","html_url":"https://x","draft":true}'),
      isNull,
    );
  });

  testWidgets(
    'desktop sidebar shows update notice, opens release URL on tap, and supports dismiss',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      var latest = const AppRelease(
        tag: 'v0.2.0',
        htmlUrl: 'https://github.com/XuliGan4eg2006/rentgen/releases/tag/v0.2.0',
      );
      final openedUrls = <String>[];

      final app = AppController(
        core: FakeCore(),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
        checkAppUpdateFn: ({int? proxyPort}) async => latest,
        openExternalUrlFn: (url) async {
          openedUrls.add(url);
          return true;
        },
      );
      await tester.runAsync(() async {
        await app.init();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });

      tester.view.physicalSize = const Size(1280, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: AppShell(app: app),
          ),
        );
        await tester.pump();

        final notice = find.byKey(const Key('sidebar-update'));
        expect(notice, findsOneWidget);
        expect(find.text('Update available'), findsOneWidget);
        expect(find.text('v0.2.0 · View release →'), findsOneWidget);

        // Clicking the notice opens the GitHub Release URL.
        await tester.tap(find.text('v0.2.0 · View release →'));
        await tester.pump();
        expect(openedUrls, [
          'https://github.com/XuliGan4eg2006/rentgen/releases/tag/v0.2.0',
        ]);

        // Dismissing hides the notice for v0.2.0.
        await tester.tap(find.byTooltip('Dismiss update notification'));
        await tester.pump();
        expect(notice, findsNothing);
        expect(app.settings.dismissedUpdateTag, 'v0.2.0');

        // A newer release (v0.3.0) automatically re-shows the notice.
        latest = const AppRelease(
          tag: 'v0.3.0',
          htmlUrl: 'https://github.com/XuliGan4eg2006/rentgen/releases/tag/v0.3.0',
        );
        await tester.runAsync(() => app.checkAppUpdate(silent: true));
        await tester.pump();
        expect(notice, findsOneWidget);
        expect(find.text('v0.3.0 · View release →'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await app.shutdown();
          app.dispose();
        });
      }
    },
  );
}
