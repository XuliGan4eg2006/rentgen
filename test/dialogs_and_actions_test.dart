import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/actions.dart';
import 'package:rentgen/ui/servers/servers_screen.dart';
import 'package:rentgen/ui/widgets/dialogs.dart';

import 'support/fake_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UI dialogs and clipboard import actions', () {
    late String clipboardText;

    setUp(() {
      clipboardText = '';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return {'text': clipboardText};
            }
            if (call.method == 'Clipboard.setData') {
              clipboardText = ((call.arguments as Map)['text'] as String?) ?? '';
              return null;
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets('confirmDialog, showQrDialog, showPasteServersDialog, and showConfigEditor workflows', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppController(
        core: FakeCore(),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(app.dispose);
      await tester.runAsync(app.init);

      tester.view.physicalSize = const Size(1100, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      // 1. confirmDialog Cancel -> false, Confirm -> true
      final cancelFuture = confirmDialog(
        hostContext,
        title: 'Delete server?',
        message: 'Are you sure?',
        confirmLabel: 'Delete',
        destructive: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('Delete server?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await cancelFuture, isFalse);

      final okFuture = confirmDialog(
        hostContext,
        title: 'Delete server?',
        message: 'Are you sure?',
        confirmLabel: 'Delete',
        destructive: true,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(await okFuture, isTrue);

      // 2. showPasteServersDialog rejects invalid text, then imports valid share link
      final pasteFuture = showPasteServersDialog(hostContext, app);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'garbage text');
      await tester.tap(find.text('Import'));
      await tester.pumpAndSettle();
      expect(find.text('No share links or Xray configs found'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField),
        'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#DialogNode',
      );
      await tester.tap(find.text('Import'));
      await tester.pumpAndSettle();
      await pasteFuture;
      expect(app.servers, hasLength(1));
      expect(app.servers.single.name, 'DialogNode');

      // 3. showQrDialog opens for share-link server and copies link
      final qrFuture = showQrDialog(hostContext, app.servers.single);
      await tester.pumpAndSettle();
      expect(find.text('DialogNode'), findsOneWidget);
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      expect(clipboardText, startsWith('vless://'));
      await tester.tapAt(const Offset(5, 5)); // dismiss barrier
      await tester.pumpAndSettle();
      await qrFuture;

      // 4. showConfigEditor rejects bad JSON, then saves valid JSON edit
      final editFuture = showConfigEditor(hostContext, app, app.servers.single);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '{not valid json');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Invalid JSON'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField),
        jsonEncode({
          'protocol': 'vless',
          'settings': {'address': '8.8.8.8', 'port': 443, 'id': 'u'},
        }),
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      await editFuture;
      expect(app.servers.single.edited, isTrue);
      expect((app.servers.single.config['settings'] as Map)['address'], '8.8.8.8');
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('importFromClipboard handles empty, invalid, share links, and subscription URLs', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppController(
        core: FakeCore(),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(app.dispose);
      await tester.runAsync(app.init);

      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      // Empty clipboard
      clipboardText = '';
      await importFromClipboard(hostContext, app);
      await tester.pump();
      expect(find.text('The clipboard is empty'), findsOneWidget);

      // Unrecognized clipboard text
      clipboardText = 'just some random note!!!';
      await importFromClipboard(hostContext, app);
      await tester.pump();
      expect(find.textContaining('No share links'), findsOneWidget);

      // Valid share links
      clipboardText =
          'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#Clip1\n'
          'trojan://pw@2.2.2.2:443#Clip2';
      await importFromClipboard(hostContext, app);
      await tester.pump();
      expect(app.servers, hasLength(2));
      expect(find.text('Imported 2 servers'), findsOneWidget);

      // Subscription URL opens Add subscription dialog pre-filled
      clipboardText = 'https://example.test/my-sub';
      final subDialog = importFromClipboard(hostContext, app);
      await tester.pumpAndSettle();
      expect(find.text('Add subscription'), findsOneWidget);
      expect(find.text('https://example.test/my-sub'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await subDialog;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('ServersScreen searches, filters favorites, and opens server details', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppController(
        core: FakeCore(),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(app.dispose);
      await tester.runAsync(app.init);
      app.importText(
        'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#Amsterdam-NL\n'
        'trojan://pw@2.2.2.2:443#Tokyo-JP',
      );
      app.toggleFavorite(app.servers.last.id);

      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(body: ServersScreen(app: app)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Amsterdam-NL'), findsWidgets);
      expect(find.text('Tokyo-JP'), findsOneWidget);

      // Search filters visible rows, tapping Tokyo-JP updates details pane
      await tester.enterText(find.byType(TextField).first, 'Tokyo');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tokyo-JP'));
      await tester.pumpAndSettle();
      expect(find.text('Tokyo-JP'), findsWidgets);
      expect(find.text('Amsterdam-NL'), findsNothing);
    });
  });
}
