import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show Key;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rentgen/core/android_core.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/main.dart' show RentgenApp;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('embedded libXray exposes version and executes pingBatch', (
    tester,
  ) async {
    if (!Platform.isAndroid) return;

    final core = AndroidXrayCore();
    final version = await core.xrayVersion();
    expect(
      version,
      isNotNull,
      reason: 'Expected libXray.aar to return an Xray-core version string',
    );
    expect(version!.trim(), isNotEmpty);

    // Build 6 direct freedom profiles to verify automatic chunking (<= 5 per
    // libXray pingBatch call) and real in-process HTTP probing on device.
    final servers = [
      for (var i = 0; i < 6; i++)
        Server(
          id: 'smoke-$i',
          name: 'Direct Smoke $i',
          kind: ServerKind.link,
          config: const {'tag': 'proxy', 'protocol': 'freedom'},
        ),
    ];

    final results = await core.pingBatch(servers, timeoutSeconds: 10);
    expect(results, hasLength(servers.length));
    for (var i = 0; i < results.length; i++) {
      expect(
        results[i].ok,
        isTrue,
        reason: 'Ping item $i failed: ${results[i].error}',
      );
      expect(results[i].delayMs, greaterThan(0));
    }
  });

  testWidgets('app boots cleanly and navigates all mobile tabs', (
    tester,
  ) async {
    final paths = await AppPaths.get();
    final app = AppController(paths: paths);
    await app.init();

    try {
      await tester.pumpWidget(RentgenApp(app: app));
      await tester.pumpAndSettle(const Duration(seconds: 2));

      final nav = find.byKey(const Key('mobile-nav'));
      expect(nav, findsOneWidget);
      expect(find.byKey(const Key('mobile-status')), findsOneWidget);

      for (final label in ['Servers', 'Logs', 'Settings', 'Home']) {
        await tester.tap(find.descendant(of: nav, matching: find.text(label)));
        await tester.pumpAndSettle(const Duration(seconds: 1));
        if (label == 'Settings' && Platform.isAndroid) {
          expect(find.text('Android VPN'), findsOneWidget);
        }
      }
    } finally {
      await app.shutdown();
      app.dispose();
    }
  });
}
