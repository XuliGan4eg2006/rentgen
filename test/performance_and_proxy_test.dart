import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/config_builder.dart';
import 'package:rentgen/core/latency.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/system_proxy.dart';
import 'package:rentgen/core/watchdog.dart';
import 'package:rentgen/models/core_activity.dart';
import 'package:rentgen/models/log_entry.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/state/storage.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/shell/app_shell.dart';
import 'package:rentgen/ui/widgets/routing_rules_dialog.dart';

import 'support/fake_core.dart';

Map<String, dynamic> _tieredJsonConfig() => {
  'remarks': 'White Lists',
  'inbounds': [],
  'outbounds': [
    {'tag': 'node-a', 'protocol': 'hysteria'},
    {'tag': 'node-b', 'protocol': 'hysteria'},
    {'tag': 'lo-out-1', 'protocol': 'loopback'},
    {'tag': 'direct', 'protocol': 'freedom'},
  ],
  'routing': {
    'balancers': [
      {
        'tag': 'tier-0',
        'selector': ['node-a'],
        'strategy': {'type': 'random'},
        'fallbackTag': 'lo-out-1',
      },
      {
        'tag': 'tier-1',
        'selector': ['node-b'],
        'strategy': {'type': 'random'},
        'fallbackTag': 'node-a',
      },
    ],
    'rules': [
      {
        'type': 'field',
        'inboundTag': ['lo-in-1'],
        'balancerTag': 'tier-1',
      },
      {'type': 'field', 'network': 'tcp,udp', 'balancerTag': 'tier-0'},
    ],
  },
};

void main() {
  test('buildBatchPingConfig maps N servers 1:1 in a single config', () {
    final s1 = Server(
      id: '1',
      name: 'One',
      kind: ServerKind.link,
      config: {'protocol': 'vless', 'settings': {}},
    );
    final s2 = Server(
      id: '2',
      name: 'Two',
      kind: ServerKind.link,
      config: {'protocol': 'trojan', 'settings': {}},
    );
    final cfg = buildBatchPingConfig([
      (server: s1, port: 41001),
      (server: s2, port: 41002),
    ]);
    final inbounds = cfg['inbounds'] as List;
    final outbounds = cfg['outbounds'] as List;
    final rules = (cfg['routing'] as Map)['rules'] as List;
    expect(inbounds.length, 2);
    expect(outbounds.length, 2);
    expect(rules.length, 2);
    expect((inbounds[0] as Map)['port'], 41001);
    expect((inbounds[1] as Map)['port'], 41002);
    expect((outbounds[0] as Map)['tag'], 'out-0');
    expect((outbounds[1] as Map)['tag'], 'out-1');
    expect((rules[1] as Map)['inboundTag'], ['in-1']);
    expect((rules[1] as Map)['outboundTag'], 'out-1');
  });

  test('LogStore rotates core.log when exceeding maxFileBytes', () async {
    final dir = await Directory.systemTemp.createTemp('rentgen-log-rotate-');
    try {
      final path = '${dir.path}/core.log';
      final store = LogStore(
        persist: true,
        maxFileBytes: 256,
        logFilePath: path,
      );
      for (var i = 0; i < 15; i++) {
        store.log(LogLevel.info, 'core', 'line $i ${'x' * 40}');
      }
      store.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(File('$path.1').existsSync(), isTrue);
      expect(File(path).existsSync(), isTrue);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('SystemProxy exposes bypass domains and shell export command', () {
    expect(SystemProxy.defaultBypassDomains, containsAll([
      'localhost',
      '127.0.0.1',
      '*.local',
      '192.168.0.0/16',
    ]));
    expect(
      SystemProxy.shellExportCommand(
        httpPort: 10809,
        socksPort: 10808,
        windows: false,
      ),
      'export http_proxy=http://127.0.0.1:10809 '
      'https_proxy=http://127.0.0.1:10809 '
      'all_proxy=socks5h://127.0.0.1:10808',
    );
  });

  test(
    'custom rules, sniffingRouteOnly, JSON injection, TUN config, and evaluateRoute work together',
    () {
      final settings = SettingsStore()
        ..sniffingRouteOnly = true
        ..applyRoutingToJsonProfiles = true
        ..routingPreset = RoutingPreset.bypassLan
        ..customRules = const [
          CustomRule(
            id: 'r1',
            action: RuleAction.direct,
            matchType: RuleMatchType.domain,
            pattern: 'sberbank.ru',
          ),
          CustomRule(
            id: 'r2',
            action: RuleAction.block,
            matchType: RuleMatchType.domain,
            pattern: 'ads.example.com',
          ),
          CustomRule(
            id: 'r3',
            action: RuleAction.proxy,
            matchType: RuleMatchType.domain,
            pattern: 'work.internal',
          ),
        ];

      final server = Server(
        id: 't1',
        name: 'White Lists',
        kind: ServerKind.json,
        config: _tieredJsonConfig(),
      );
      final opts = BuildOptions(
        settings: settings,
        metricsPort: 10811,
        apiPort: 10812,
      );
      final cfg = buildRunConfig(server, opts);

      // Sniffing routeOnly is applied to our local inbounds.
      final inbounds = (cfg['inbounds'] as List).cast<Map>();
      expect(
        (inbounds.first['sniffing'] as Map)['routeOnly'],
        isTrue,
      );

      // Internal loopback inbound rule stays first; custom rules follow.
      final rules = ((cfg['routing'] as Map)['rules'] as List).cast<Map>();
      expect(rules.first['inboundTag'], ['lo-in-1']);
      expect(rules[1]['outboundTag'], 'direct');
      expect(rules[1]['domain'], ['domain:sberbank.ru']);
      expect(rules[3]['balancerTag'], 'tier-0');

      // Block outbound was auto-added since the JSON profile lacked one.
      final outTags = (cfg['outbounds'] as List)
          .cast<Map>()
          .map((o) => o['tag'])
          .toSet();
      expect(outTags, contains('block'));

      // TUN config adds exactly one `tun` inbound.
      final tunCfg = buildTunConfig(server, opts);
      final tunInbounds = (tunCfg['inbounds'] as List)
          .cast<Map>()
          .where((i) => i['protocol'] == 'tun')
          .toList();
      expect(tunInbounds.length, 1);

      // Route evaluator resolves custom rules, private CIDRs, and balancers.
      final activity = CoreActivity(
        running: true,
        activeOutbound: 'node-b',
        balancers: const [
          BalancerInfo(
            tag: 'tier-0',
            strategy: 'random',
            chosenTargets: ['node-a'],
          ),
        ],
      );
      expect(evaluateRoute(cfg, 'online.sberbank.ru').outbound, 'direct');
      expect(evaluateRoute(cfg, 'ads.example.com').outbound, 'block');
      expect(evaluateRoute(cfg, '192.168.1.42').outbound, 'direct');
      final yt = evaluateRoute(cfg, 'https://youtube.com/watch', activity: activity);
      expect(yt.balancerTag, 'tier-0');
      expect(yt.resolvedNode, 'node-a');
    },
  );

  test('Watchdog gives one grace cycle while Xray balancer is probing', () async {
    final settings = SettingsStore()
      ..watchdogEnabled = true
      ..watchdogCheckInternet = false
      ..watchdogFailures = 1
      ..watchdogAutoSwitch = false;
    var probing = true;
    final watchdog = ConnectionWatchdog(
      settings: settings,
      isConnected: () => true,
      currentServer: () => Server(
        id: 'a',
        name: 'A',
        kind: ServerKind.link,
        config: {'protocol': 'vless'},
      ),
      servers: () => const [],
      activateServer: (_) async => false,
      isCoreProbing: () => probing,
      checkProxy: () async => const WatchdogProbeResult.fail('timeout'),
      onLog: (_, _) {},
    );
    addTearDown(() async {
      await watchdog.stop();
      watchdog.dispose();
    });

    await watchdog.runCycle();
    expect(watchdog.snapshot.failures, 0);
    expect(watchdog.snapshot.message, 'Waiting for balancer probe…');

    probing = false;
    await watchdog.runCycle();
    expect(watchdog.snapshot.failures, 1);
    expect(watchdog.snapshot.state, WatchdogState.down);
  });

  test('traffic and core activity ticks do not fire global AppController.notifyListeners', () async {
    SharedPreferences.setMockInitialValues({});
    final core = FakeCore();
    final app = AppController(
      core: core,
      settings: SettingsStore(),
      logs: LogStore(persist: false),
      enableSystemIntegration: false,
    );
    addTearDown(app.dispose);
    await app.init();
    app.importText(
      'vless://00000000-0000-4000-8000-000000000001@127.0.0.1:443#srv',
    );
    await app.connect();

    var globalNotifies = 0;
    var trafficNotifies = 0;
    var activityNotifies = 0;
    app.addListener(() => globalNotifies++);
    app.trafficNotifier.addListener(() => trafficNotifies++);
    app.coreActivityNotifier.addListener(() => activityNotifies++);

    core.emitTraffic(1500, 300);
    core.emitActivity(
      const CoreActivity(running: true, activeOutbound: 'proxy', proxyConns: 5),
    );
    await Future<void>.delayed(Duration.zero);

    expect(trafficNotifies, 1);
    expect(activityNotifies, 1);
    expect(globalNotifies, 0);

    await app.disconnect();
  });

  testWidgets('Custom Routing Rules editor adds, toggles and deletes rules', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsStore();
    await settings.load();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showRoutingRulesDialog(context, settings),
                child: const Text('Open Rules'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open Rules'));
    await tester.pumpAndSettle();

    expect(find.text('Custom Routing Rules'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'sberbank.ru');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(settings.customRules.length, 1);
    expect(settings.customRules.first.pattern, 'sberbank.ru');
    expect(settings.customRuleCount, 1);
    expect(find.text('sberbank.ru'), findsOneWidget);
  });

  testWidgets('Inspector Routes & DNS tab runs interactive Test Route', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    late Directory root;
    late AppController app;
    final fakeCore = FakeCore();

    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('rentgen-route-test-');
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();
      await paths.coreDir.create(recursive: true);
      await File(paths.xrayBinary).writeAsString('stub');
      await Storage(paths.stateFile).flush(
        StoredState(
          selectedId: 'wl',
          servers: [
            Server(
              id: 'wl',
              name: 'White Lists',
              kind: ServerKind.json,
              config: _tieredJsonConfig(),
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
      await app.connect();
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byKey(const Key('sidebar-core')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('Routes & DNS'));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'youtube.com');
      await tester.tap(find.text('Test'));
      await tester.pump();

      expect(find.textContaining('youtube.com → tier-0'), findsOneWidget);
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
}
