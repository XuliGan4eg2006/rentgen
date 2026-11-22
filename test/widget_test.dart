import 'dart:ui';

import 'package:flutter/widgets.dart' show SizedBox, EditableText;
import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/main.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';

Future<AppController> pumpApp(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final app = AppController(logs: LogStore(persist: false));
  await tester.pumpWidget(RentgenApp(app: app));
  return app;
}

Future<void> tearDownApp(WidgetTester tester, AppController app) async {
  if (app.isConnected) {
    final f = app.disconnect();
    await tester.pump(const Duration(seconds: 1));
    await f;
  }
  await tester.pumpWidget(const SizedBox());
  app.dispose();
}

void main() {
  testWidgets('home connects and disconnects', (tester) async {
    final app = await pumpApp(tester);
    expect(find.text('Not connected'), findsOneWidget);

    await tester.tap(find.text('Connect'));
    await tester.pump();
    expect(find.text('Connecting…'), findsWidgets);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Connected'), findsOneWidget);

    await tester.tap(find.text('Disconnect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Not connected'), findsOneWidget);
    await tearDownApp(tester, app);
  });

  testWidgets('servers tab filters, inspects and favourites', (tester) async {
    final app = await pumpApp(tester);
    await tester.tap(find.text('Servers'));
    await tester.pumpAndSettle();

    expect(find.text('All · 12'), findsOneWidget);
    expect(find.text('Timeout'), findsOneWidget); // Warsaw

    await tester.tap(find.text('Favorites · 2'));
    await tester.pump();
    expect(find.text('Amsterdam'), findsNothing);

    await tester.tap(find.text('All · 12'));
    await tester.pump();
    await tester.tap(find.text('Amsterdam'));
    await tester.pumpAndSettle();
    expect(find.text('Trojan · TCP · TLS'), findsOneWidget); // details panel

    await tester.tap(find.byTooltip('Add to favorites').first);
    await tester.pump();
    expect(find.text('Favorites · 3'), findsOneWidget);
    await tearDownApp(tester, app);
  });

  testWidgets('logs tab shows core output after connecting', (tester) async {
    final app = await pumpApp(tester);
    await tester.tap(find.text('Connect'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 700));

    await tester.tap(find.text('Logs'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Xray-core started'), findsOneWidget);
    expect(find.textContaining('Xray-core running · PID'), findsOneWidget);

    await tester.tap(find.text('DNS'));
    await tester.pump();
    expect(find.textContaining('using DoH server'), findsOneWidget);
    await tearDownApp(tester, app);
  });

  testWidgets('settings toggles and search', (tester) async {
    final app = await pumpApp(tester);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('CONNECTION'), findsOneWidget);
    expect(find.text('APP'), findsOneWidget);

    expect(app.settings.allowLan, isFalse);
    final lan = find.bySemanticsLabel('Allow connections from LAN').last;
    await tester.ensureVisible(lan);
    await tester.pumpAndSettle();
    await tester.tap(lan);
    await tester.pump();
    expect(app.settings.allowLan, isTrue);

    await tester.enterText(find.byType(EditableText).first, 'dns');
    await tester.pumpAndSettle();
    expect(find.text('FakeDNS'), findsOneWidget);
    expect(find.text('Launch at login'), findsNothing);
    await tearDownApp(tester, app);
  });
}
