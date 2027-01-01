import 'dart:ui' show PictureRecorder;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/proxy_core.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/home/bottom_row.dart';

import 'support/fake_core.dart';

const _link = 'vless://00000000-0000-4000-8000-000000000001@127.0.0.1:443#a';

AppController _app(FakeCore core) => AppController(
  core: core,
  settings: SettingsStore(),
  logs: LogStore(persist: false),
  enableSystemIntegration: false,
);

/// Lets the core's stream deliver what it was given.
Future<void> _delivered() => Future<void>.delayed(Duration.zero);

List<List<double>> _graphed(WidgetTester tester) => tester
    .widgetList<TrafficGraph>(find.byType(TrafficGraph))
    .map((g) => g.samples)
    .toList();

void main() {
  test(
    'traffic history keeps the last minute of the current session',
    () async {
      SharedPreferences.setMockInitialValues({});
      final core = FakeCore();
      final app = _app(core);
      addTearDown(app.dispose);
      await app.init();
      app.importText(_link);

      // Nothing is recorded, or shown, while disconnected.
      core.emitTraffic(1, 2);
      await _delivered();
      expect(app.traffic, isNull);
      expect(app.trafficHistory, isEmpty);

      await app.connect();
      expect(app.traffic, isNull);
      expect(app.trafficHistory, isEmpty);

      const keep = AppController.trafficHistoryLength;
      for (var i = 1; i <= keep + 5; i++) {
        core.emitTraffic(i * 1000.0, i * 100.0);
      }
      await _delivered();

      final history = app.trafficHistory;
      expect(history, hasLength(keep));
      expect(history.first.downBps, 6 * 1000.0);
      expect(history.last.downBps, (keep + 5) * 1000.0);
      expect(history.last.upBps, (keep + 5) * 100.0);
      expect(app.traffic?.downBps, (keep + 5) * 1000.0);
      expect(
        () => history.add(const TrafficSample(0, 0)),
        throwsUnsupportedError,
      );

      await app.disconnect();
      expect(app.traffic, isNull);
      expect(app.trafficHistory, isEmpty);
    },
  );

  test(
    'graph points sit at the right edge and scale to the busiest sample',
    () {
      const size = Size(90, 30);
      final color = AppColors.primary;
      const top = TrafficGraphPainter.stroke / 2;
      const bottom = 30.0 - 1;

      // Three of four samples: the oldest one step in from the left.
      final painter = TrafficGraphPainter(
        samples: const [0, 100, 50],
        maxSamples: 4,
        color: color,
      );
      final points = painter.points(size);
      expect(points.map((o) => o.dx), [30, 60, 90]);
      expect(points.map((o) => o.dy), [bottom, top, (top + bottom) / 2]);

      // A full window starts at the left edge.
      final full = TrafficGraphPainter(
        samples: const [0, 0, 0, 0],
        maxSamples: 4,
        color: color,
      );
      expect(full.points(size).first.dx, 0);
      // Idle traffic hugs the baseline instead of dividing by zero.
      expect(full.points(size).map((o) => o.dy), everyElement(bottom));
      expect(
        TrafficGraphPainter(
          samples: const [],
          maxSamples: 4,
          color: color,
        ).points(size),
        isEmpty,
      );

      // Painting runs for no, one and many samples.
      final canvas = Canvas(PictureRecorder());
      for (final samples in [
        <double>[],
        [5.0],
        List.generate(60, (i) => i * 997.0),
      ]) {
        TrafficGraphPainter(
          samples: samples,
          maxSamples: 60,
          color: color,
        ).paint(canvas, const Size(97, 34));
      }
    },
  );

  testWidgets('speeds card draws one graph per direction under its rate', (
    tester,
  ) async {
    const samples = [
      TrafficSample(0, 50),
      TrafficSample(100, 10),
      TrafficSample(50, 90),
    ];
    Future<void> pump(TrafficSample? sample) => tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 260,
              child: SpeedsCard(sample: sample, history: samples),
            ),
          ),
        ),
      ),
    );

    await pump(samples.last);
    await tester.pump();
    expect(find.text('50 B/s'), findsOneWidget);
    expect(find.text('90 B/s'), findsOneWidget);
    expect(_graphed(tester), [
      [0, 100, 50],
      [50, 10, 90],
    ]);
    expect(
      tester
          .widgetList<TrafficGraph>(find.byType(TrafficGraph))
          .map((g) => g.color),
      [AppColors.primary, AppColors2.warning],
    );
    final connectedHeight = tester.getSize(find.byType(SpeedsCard)).height;

    // Without a connection: dashes and empty graphs, in a card of the same
    // height, so the row does not jump.
    await pump(null);
    await tester.pumpAndSettle();
    expect(find.text('—'), findsNWidgets(2));
    expect(_graphed(tester), [[], []]);
    expect(tester.getSize(find.byType(SpeedsCard)).height, connectedHeight);
  });

  testWidgets('the bottom row graphs what the core reports', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final core = FakeCore();
    final app = _app(core);
    await tester.runAsync(() async {
      await app.init();
      app.importText(_link);
      await app.connect();
      for (var i = 1; i <= 3; i++) {
        core.emitTraffic(i * 1000.0, i * 500.0);
      }
      await _delivered();
    });

    // As on Home, the row is rebuilt on every change of the app.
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
    expect(find.text('3 KB/s'), findsOneWidget);
    expect(find.text('2 KB/s'), findsOneWidget);
    expect(_graphed(tester), [
      [1000, 2000, 3000],
      [500, 1000, 1500],
    ]);

    // Disconnecting empties the graphs with the rates.
    await tester.runAsync(app.disconnect);
    await tester.pumpAndSettle();
    expect(find.text('3 KB/s'), findsNothing);
    expect(find.text('2 KB/s'), findsNothing);
    expect(_graphed(tester), [[], []]);

    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });
}
