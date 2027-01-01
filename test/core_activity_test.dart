import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/config_builder.dart';
import 'package:rentgen/core/geo.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/proxy_core.dart';
import 'package:rentgen/models/core_activity.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/state/storage.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/shell/app_shell.dart';

import 'support/fake_core.dart';

Map<String, dynamic> _leastLoadConfig() => {
  'remarks': 'AUTO',
  'inbounds': [],
  'outbounds': [
    {
      'tag': 'proxy',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {'address': '1.1.1.1', 'port': 443},
        ],
      },
    },
    {
      'tag': 'proxy-2',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {'address': '2.2.2.2', 'port': 443},
        ],
      },
    },
    {
      'tag': 'proxy-3',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {'address': '3.3.3.3', 'port': 443},
        ],
      },
    },
    {'tag': 'direct', 'protocol': 'freedom'},
    {'tag': 'block', 'protocol': 'blackhole'},
  ],
  'routing': {
    'balancers': [
      {
        'tag': 'Balancer',
        'selector': ['proxy-'],
        'strategy': {'type': 'leastLoad'},
        'fallbackTag': 'proxy',
      },
    ],
    'rules': [],
  },
  'observatory': {
    'probeUrl': 'http://cp.cloudflare.com/generate_204',
    'probeInterval': '30m',
    'subjectSelector': ['proxy-'],
    'enableConcurrency': true,
  },
};

Map<String, dynamic> _burstTieredConfig() => {
  'remarks': 'White Lists',
  'inbounds': [],
  'outbounds': [
    {
      'tag': 'NL+-RU-BS-5-1810baea6351',
      'protocol': 'hysteria',
      'settings': {'address': '10.0.0.1', 'port': 443},
    },
    {
      'tag': 'FI+-RU-BS-3-69e172d1d9be',
      'protocol': 'hysteria',
      'settings': {'address': '10.0.0.2', 'port': 443},
    },
    {'tag': 'lo-out-1', 'protocol': 'loopback'},
    {'tag': 'direct', 'protocol': 'freedom'},
  ],
  'routing': {
    'balancers': [
      {
        'tag': 'tier-0',
        'selector': ['NL+-RU-BS-5-1810baea6351'],
        'strategy': {'type': 'random'},
        'fallbackTag': 'lo-out-1',
      },
      {
        'tag': 'tier-1',
        'selector': ['FI+-RU-BS-3-69e172d1d9be'],
        'strategy': {'type': 'random'},
        'fallbackTag': 'NL+-RU-BS-5-1810baea6351',
      },
    ],
    'rules': [],
  },
  'burstObservatory': {
    'subjectSelector': ['NL+-RU-BS-5-1810baea6351', 'FI+-RU-BS-3-69e172d1d9be'],
    'pingConfig': {
      'destination': 'https://connectivitycheck.gstatic.com/generate_204',
      'interval': '15s',
      'sampling': 2,
      'timeout': '2500ms',
    },
  },
};

void main() {
  group('CoreActivity parsers & config metadata', () {
    test('parseGoDuration handles compound Go durations', () {
      expect(parseGoDuration('30m'), const Duration(minutes: 30));
      expect(parseGoDuration('10s'), const Duration(seconds: 10));
      expect(parseGoDuration('2500ms'), const Duration(milliseconds: 2500));
      expect(
        parseGoDuration('1h30m15s'),
        const Duration(hours: 1, minutes: 30, seconds: 15),
      );
      expect(parseGoDuration('invalid'), isNull);
      expect(parseGoDuration(''), isNull);
    });

    test('parseDebugVarsObservatory parses map and sentinel values', () {
      final parsed = parseDebugVarsObservatory({
        'observatory': {
          'proxy-2': {
            'alive': true,
            'delay': 48,
            'outbound_tag': 'proxy-2',
            'last_try_time': 1700000000,
            'last_seen_time': 1700000000,
          },
          'proxy-3': {
            'alive': false,
            'delay': 99999999,
            'outbound_tag': 'proxy-3',
            'last_try_time': 1700000005000,
            'last_error_reason': 'context deadline exceeded',
          },
        },
      });
      expect(parsed.length, 2);
      expect(parsed['proxy-2']!.alive, isTrue);
      expect(parsed['proxy-2']!.delayMs, 48);
      expect(
        parsed['proxy-2']!.lastTryAt,
        DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000),
      );
      expect(parsed['proxy-3']!.alive, isFalse);
      expect(parsed['proxy-3']!.delayMs, isNull);
      expect(parsed['proxy-3']!.lastError, 'context deadline exceeded');
      expect(
        parsed['proxy-3']!.lastTryAt,
        DateTime.fromMillisecondsSinceEpoch(1700000005000),
      );
    });

    test('parseBalancerInfoJson supports snake_case and camelCase', () {
      final snake = parseBalancerInfoJson('''
      {
        "balancer": {
          "override": {"target": "proxy-3"},
          "principle_target": {"tag": ["proxy-2", "proxy-3"]}
        }
      }
      ''');
      expect(snake, isNotNull);
      expect(snake!.targets, ['proxy-2', 'proxy-3']);
      expect(snake.overrideTarget, 'proxy-3');

      final camel = parseBalancerInfoJson('''
      {
        "balancer": {
          "principleTarget": {"tag": ["proxy-2"]}
        }
      }
      ''');
      expect(camel, isNotNull);
      expect(camel!.targets, ['proxy-2']);
      expect(camel.overrideTarget, isNull);
    });

    test('CoreConfigMeta parses observatory & burstObservatory configs', () {
      final metaA = CoreConfigMeta.fromConfig(_leastLoadConfig());
      expect(metaA.hasBalancers, isTrue);
      expect(metaA.hasObservatory, isTrue);
      expect(metaA.observatoryKind, 'observatory');
      expect(metaA.probeInterval, const Duration(minutes: 30));
      expect(metaA.expectedObservedTags, ['proxy-2', 'proxy-3']);
      expect(metaA.outboundEndpoints['proxy-2'], '2.2.2.2:443');

      final metaB = CoreConfigMeta.fromConfig(_burstTieredConfig());
      expect(metaB.hasBalancers, isTrue);
      expect(metaB.observatoryKind, 'burstObservatory');
      expect(metaB.probeInterval, const Duration(seconds: 15));
      expect(metaB.loopbackTags, contains('lo-out-1'));
      expect(metaB.expectedObservedTags.length, 2);
    });

    test('compactTag shortens long random hex suffixes cleanly', () {
      expect(
        CoreActivity.compactTag('NL+-RU-BS-5-1810baea6351'),
        'NL+-RU-BS-5',
      );
      expect(
        CoreActivity.compactTag('bs-2269fc4e85b14c2180898eebf1d4481d'),
        'bs-2269fc',
      );
      expect(CoreActivity.compactTag('proxy-7'), 'proxy-7');
    });

    test('buildRunConfig enables RoutingService API only for balancers', () {
      final settings = SettingsStore();
      final balancerServer = Server(
        id: 'b1',
        name: 'AUTO',
        kind: ServerKind.json,
        config: _leastLoadConfig(),
      );
      final plainServer = Server(
        id: 'p1',
        name: 'Direct',
        kind: ServerKind.link,
        config: {'protocol': 'freedom'},
      );

      final withBal = buildRunConfig(
        balancerServer,
        BuildOptions(settings: settings, metricsPort: 10811, apiPort: 10812),
      );
      expect(withBal['api'], {
        'tag': 'api',
        'listen': '127.0.0.1:10812',
        'services': ['RoutingService'],
      });

      final withoutBal = buildRunConfig(
        plainServer,
        BuildOptions(settings: settings, metricsPort: 10811, apiPort: 10812),
      );
      expect(withoutBal.containsKey('api'), isFalse);
    });

    test('parseDnsLogLine parses both Xray DNS log formats', () {
      final t = DateTime(2026, 12, 31, 19, 10, 0);
      final modern = parseDnsLogLine(
        'TCPL//127.0.0.1:25353 got answer: example.test. TypeA -> [127.0.0.1], rtt: 9.630583ms, lock: 2.584µs',
        t,
      );
      expect(modern, isNotNull);
      expect(modern!.server, 'TCPL//127.0.0.1:25353');
      expect(modern.domain, 'example.test');
      expect(modern.recordType, 'TypeA');
      expect(modern.answers, ['127.0.0.1']);
      expect(modern.rttMs, 10);

      final classic = parseDnsLogLine(
        'UDP:8.8.8.8:53 got answer: google.com. -> [142.250.74.46, 142.250.74.78] 24ms',
        t,
      );
      expect(classic, isNotNull);
      expect(classic!.domain, 'google.com');
      expect(classic.answers, ['142.250.74.46', '142.250.74.78']);
      expect(classic.rttMs, 24);

      final empty = parseDnsLogLine(
        'UDP:1.1.1.1:53 got answer: nx.invalid. TypeAAAA -> [] 12ms',
        t,
      );
      expect(empty, isNotNull);
      expect(empty!.answers, isEmpty);
    });

    test('parseDebugVarsMemAlloc and traffic split compute bytes accurately', () {
      expect(
        parseDebugVarsMemAlloc({'memstats': {'Alloc': 29360128}}),
        29360128,
      );
      expect(CoreActivity.formatBytes(29360128), '28.0 MB');
      expect(CoreActivity.formatBytes(5120), '5 KB');

      final meta = CoreConfigMeta.fromConfig(_leastLoadConfig());
      final a = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: const {},
        outboundTraffic: const {
          'proxy-2': OutboundTraffic(
            tag: 'proxy-2',
            totalDown: 10 << 20,
            totalUp: 2 << 20,
          ),
          'direct': OutboundTraffic(
            tag: 'direct',
            totalDown: 3 << 20,
            totalUp: 1 << 20,
          ),
        },
        memAllocBytes: 29360128,
      );
      expect(a.proxyTotalBytes, 12 << 20);
      expect(a.directTotalBytes, 4 << 20);
      expect(a.memAllocBytes, 29360128);
    });
  });

  group('XrayCore.buildCoreActivity resolution', () {
    test('reports probing while awaiting initial observatory results', () {
      final meta = CoreConfigMeta.fromConfig(_leastLoadConfig());
      final now = DateTime(2026, 12, 31, 19, 0, 0);
      final a = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: const {},
        outboundTraffic: const {},
        probingUntil: now.add(const Duration(seconds: 10)),
        now: now,
      );
      expect(a.probeState, CoreProbeState.probing);
      expect(a.statusNote, 'Pinging 2 balancer nodes…');
      expect(a.nextProbeLabel(now), 'checking…');
    });

    test('reports chosen node & delay for healthy leastLoad balancer', () {
      final meta = CoreConfigMeta.fromConfig(_leastLoadConfig());
      final now = DateTime(2026, 12, 31, 19, 0, 30);
      final a = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: [
          meta.balancers.first.copyWith(chosenTargets: const ['proxy-2']),
        ],
        observations: {
          'proxy-2': OutboundObservation(
            tag: 'proxy-2',
            alive: true,
            delayMs: 42,
            lastTryAt: now.subtract(const Duration(seconds: 10)),
          ),
          'proxy-3': OutboundObservation(
            tag: 'proxy-3',
            alive: false,
            lastError: 'timeout',
            lastTryAt: now.subtract(const Duration(seconds: 10)),
          ),
        },
        outboundTraffic: const {},
        lastProbeAt: now.subtract(const Duration(seconds: 10)),
        now: now,
      );
      expect(a.probeState, CoreProbeState.ready);
      expect(a.activeOutbound, 'proxy-2');
      expect(a.activeDelayMs, 42);
      expect(a.aliveCount, 1);
      expect(a.totalNodeCount, 2);
      expect(a.usingFallback, isFalse);
      expect(a.nextProbeLabel(now), 'in 29m 50s');
    });

    test('detects fallback outbound when traffic hits fallbackTag', () {
      final meta = CoreConfigMeta.fromConfig(_leastLoadConfig());
      final now = DateTime(2026, 12, 31, 19, 0, 30);
      final a = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: {
          'proxy-2': const OutboundObservation(
            tag: 'proxy-2',
            alive: true,
            delayMs: 120,
          ),
        },
        outboundTraffic: const {},
        lastProxyOutbound: 'proxy',
        lastProxyOutboundAt: now,
        now: now,
      );
      expect(a.activeOutbound, 'proxy');
      expect(a.usingFallback, isTrue);
      expect(a.probeState, CoreProbeState.degraded);
    });

    test('walks tiered loopback chain when tier-0 is dead', () {
      final meta = CoreConfigMeta.fromConfig(_burstTieredConfig());
      final now = DateTime(2026, 12, 31, 19, 0, 30);
      final a = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: const {
          'NL+-RU-BS-5-1810baea6351': OutboundObservation(
            tag: 'NL+-RU-BS-5-1810baea6351',
            alive: false,
            lastError: 'timeout',
          ),
          'FI+-RU-BS-3-69e172d1d9be': OutboundObservation(
            tag: 'FI+-RU-BS-3-69e172d1d9be',
            alive: true,
            delayMs: 55,
          ),
        },
        outboundTraffic: const {},
        now: now,
      );
      expect(a.activeOutbound, 'FI+-RU-BS-3-69e172d1d9be');
      expect(a.activeDelayMs, 55);
      expect(a.probeState, CoreProbeState.ready);
      expect(a.usingFallback, isFalse);
    });
  });

  testWidgets('sidebar renders Core Activity card under Watchdog and opens inspector', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    late Directory root;
    late AppController app;
    final fakeCore = FakeCore();

    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('rentgen-core-card-');
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();
      await paths.coreDir.create(recursive: true);
      await File(paths.xrayBinary).writeAsString('stub');
      await Storage(paths.stateFile).flush(
        StoredState(
          selectedId: 'auto',
          servers: [
            Server(
              id: 'auto',
              name: '🇪🇺 AUTO',
              kind: ServerKind.json,
              config: _leastLoadConfig(),
            ),
          ],
        ),
      );
      app = AppController(
        core: fakeCore,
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

      final watchdogCard = find.byKey(const Key('sidebar-watchdog'));
      final coreCard = find.byKey(const Key('sidebar-core'));
      expect(watchdogCard, findsOneWidget);
      expect(coreCard, findsOneWidget);
      // Core card sits directly underneath the Watchdog rectangle.
      expect(
        tester.getTopLeft(coreCard).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(watchdogCard).dy),
      );
      expect(
        find.descendant(of: coreCard, matching: find.text('Xray Core · Idle')),
        findsOneWidget,
      );

      // Connect and verify live probing state appears immediately.
      await tester.runAsync(app.connect);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.descendant(
          of: coreCard,
          matching: find.text('Xray Core · Probing'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: coreCard, matching: find.text('probing 2…')),
        findsOneWidget,
      );

      // Deliver observatory & balancer results from Xray.
      final meta = CoreConfigMeta.fromConfig(_leastLoadConfig());
      fakeCore.emitActivity(
        XrayCore.buildCoreActivity(
          running: true,
          meta: meta,
          balancers: [
            meta.balancers.first.copyWith(chosenTargets: const ['proxy-2']),
          ],
          observations: const {
            'proxy-2': OutboundObservation(
              tag: 'proxy-2',
              alive: true,
              delayMs: 37,
            ),
            'proxy-3': OutboundObservation(
              tag: 'proxy-3',
              alive: true,
              delayMs: 84,
            ),
          },
          outboundTraffic: const {
            'proxy-2': OutboundTraffic(
              tag: 'proxy-2',
              totalDown: 10 << 20,
              totalUp: 2 << 20,
            ),
            'direct': OutboundTraffic(
              tag: 'direct',
              totalDown: 2 << 20,
              totalUp: 0,
            ),
          },
          memAllocBytes: 29360128,
          recentRoutes: [
            CoreRouteEvent(
              time: DateTime(2026, 12, 31, 19, 10, 0),
              destination: 'example.com',
              inbound: 'socks',
              outbound: 'proxy-2',
            ),
          ],
          recentDns: [
            CoreDnsEvent(
              time: DateTime(2026, 12, 31, 19, 10, 1),
              server: 'UDP:8.8.8.8:53',
              domain: 'example.com',
              answers: const ['93.184.216.34'],
              rttMs: 19,
            ),
          ],
          recentErrors: [
            CoreErrorEvent(
              time: DateTime(2026, 12, 31, 19, 10, 2),
              module: 'access',
              message: 'rejected bad.test:443',
              isError: true,
            ),
          ],
          switchHistory: [
            CoreSwitchEvent(
              time: DateTime(2026, 12, 31, 19, 9, 55),
              from: 'proxy-3',
              to: 'proxy-2',
              delayMs: 37,
              reason: 'auto',
            ),
          ],
          proxyConns: 1,
          directConns: 2,
          blockConns: 3,
          rejectedConns: 1,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        find.descendant(of: coreCard, matching: find.text('Xray Core')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: coreCard, matching: find.text('proxy-2')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: coreCard, matching: find.text('37 ms')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: coreCard, matching: find.text('2/2 alive')),
        findsOneWidget,
      );

      // Clicking the card opens the live tabbed inspector dialog.
      await tester.tap(coreCard);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Xray Core Activity'), findsOneWidget);
      expect(find.textContaining('RAM 28.0 MB'), findsOneWidget);
      expect(find.text('12.0 MB'), findsWidgets);
      expect(find.text('2.0 MB'), findsOneWidget);
      expect(find.text('proxy-3'), findsWidgets);
      expect(find.text('84 ms'), findsWidgets);

      // Pinning proxy-3 (2nd row, after active proxy-2) triggers overrideBalancer.
      await tester.tap(find.text('Pin').at(1));
      await tester.pump();
      expect(fakeCore.overrides, [('Balancer', 'proxy-3')]);

      // Switch to Routes & DNS tab.
      await tester.tap(find.text('Routes & DNS'));
      await tester.pump();
      expect(find.text('example.com'), findsWidgets);
      expect(find.textContaining('93.184.216.34'), findsOneWidget);

      // Switch to Events tab (switch timeline + warnings/rejections).
      await tester.tap(find.text('Events'));
      await tester.pump();
      expect(find.text('proxy-3 → proxy-2'), findsOneWidget);
      expect(find.text('rejected bad.test:443'), findsOneWidget);
    } finally {
      await tester.runAsync(app.disconnect);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await app.shutdown();
        app.dispose();
        await root.delete(recursive: true);
      });
    }
  });

  test('AppController refreshes exit IP and geo when balancer switches outbound', () async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('rentgen-exit-switch-');
    AppPaths.overrideForTests(root);
    final paths = await AppPaths.get();
    await paths.coreDir.create(recursive: true);
    await File(paths.xrayBinary).writeAsString('stub');
    await Storage(paths.stateFile).flush(
      StoredState(
        selectedId: 'auto',
        servers: [
          Server(
            id: 'auto',
            name: 'AUTO',
            kind: ServerKind.json,
            config: _leastLoadConfig(),
          ),
        ],
      ),
    );
    final fakeCore = FakeCore();
    var lookups = 0;
    final app = AppController(
      core: fakeCore,
      settings: SettingsStore(),
      paths: paths,
      logs: LogStore(persist: false),
      enableSystemIntegration: false,
      lookupExit: ({int? proxyPort}) async {
        lookups++;
        return IpGeo(
          ip: '198.51.100.$lookups',
          lat: 60.17,
          lon: 24.94,
          countryCode: 'FI',
          city: 'Helsinki',
        );
      },
    );
    try {
      await app.init();
      await app.connect();
      final meta = CoreConfigMeta.fromConfig(_leastLoadConfig());

      // First balancer pick establishes initial active outbound.
      fakeCore.emitActivity(
        XrayCore.buildCoreActivity(
          running: true,
          meta: meta,
          balancers: [
            meta.balancers.first.copyWith(chosenTargets: const ['proxy-2']),
          ],
          observations: const {
            'proxy-2': OutboundObservation(tag: 'proxy-2', alive: true, delayMs: 40),
          },
          outboundTraffic: const {},
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(lookups, 0);

      // Switching to proxy-3 triggers a fresh exit IP / map geo lookup.
      fakeCore.emitActivity(
        XrayCore.buildCoreActivity(
          running: true,
          meta: meta,
          balancers: [
            meta.balancers.first.copyWith(chosenTargets: const ['proxy-3']),
          ],
          observations: const {
            'proxy-3': OutboundObservation(tag: 'proxy-3', alive: true, delayMs: 32),
          },
          outboundTraffic: const {},
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(lookups, 1);
      expect(app.exitIp, '198.51.100.1');
      expect(app.selected?.exitGeo?.city, 'Helsinki');
    } finally {
      await app.shutdown();
      app.dispose();
      await root.delete(recursive: true);
    }
  });

  testWidgets(
    'desktop Home renders 3-card dashboard with floating pills and one-click balancer pinning',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Directory root;
      late AppController app;
      final fakeCore = FakeCore();

      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('rentgen-home-redesign-');
        AppPaths.overrideForTests(root);
        final paths = await AppPaths.get();
        await paths.coreDir.create(recursive: true);
        await File(paths.xrayBinary).writeAsString('stub');
        await Storage(paths.stateFile).flush(
          StoredState(
            selectedId: 'auto',
            servers: [
              Server(
                id: 'auto',
                name: 'AUTO — Multi-Region',
                kind: ServerKind.json,
                config: _leastLoadConfig(),
              ),
              Server(
                id: 'fi',
                name: '🇫🇮 Helsinki',
                kind: ServerKind.link,
                pingMs: 41,
                config: const {'protocol': 'vless', 'settings': {}},
              ),
            ],
          ),
        );
        app = AppController(
          core: fakeCore,
          settings: SettingsStore(),
          paths: paths,
          logs: LogStore(persist: false),
          enableSystemIntegration: false,
        );
        await app.init();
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

        // While disconnected: floating pills + 3-card dashboard with QUICK SERVERS
        expect(find.text('Inspect Core'), findsOneWidget);
        expect(find.text('ACTIVE PROFILE'), findsOneWidget);
        expect(find.text('2 SERVERS'), findsOneWidget);
        expect(find.text('LIVE THROUGHPUT'), findsOneWidget);
        expect(find.text('QUICK SERVERS'), findsOneWidget);

        // Connect and emit live balancer telemetry -> 3rd card switches to BALANCER TARGETS
        await tester.runAsync(() => app.connect());
        final meta = CoreConfigMeta.fromConfig(_leastLoadConfig());
        fakeCore.emitActivity(
          XrayCore.buildCoreActivity(
            running: true,
            meta: meta,
            balancers: [
              meta.balancers.first.copyWith(chosenTargets: const ['proxy-2']),
            ],
            observations: const {
              'proxy-2': OutboundObservation(
                tag: 'proxy-2',
                alive: true,
                delayMs: 28,
              ),
              'proxy-3': OutboundObservation(
                tag: 'proxy-3',
                alive: true,
                delayMs: 34,
              ),
            },
            outboundTraffic: const {},
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('BALANCER TARGETS'), findsOneWidget);
        expect(find.text('CLICK TO PIN'), findsOneWidget);
        expect(find.text('proxy-3'), findsOneWidget);

        // Clicking a balancer node pins it directly from the Home card.
        await tester.tap(find.text('proxy-3'));
        await tester.pump();
        expect(fakeCore.overrides, [('Balancer', 'proxy-3')]);
      } finally {
        await tester.runAsync(() => app.disconnect());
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
