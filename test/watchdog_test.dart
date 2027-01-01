import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/latency.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/watchdog.dart';
import 'package:rentgen/models/log_entry.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/state/storage.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/home/home_screen.dart';
import 'package:rentgen/ui/settings/settings_screen.dart';
import 'package:rentgen/ui/shell/sidebar.dart';

import 'support/fake_core.dart';

Server _server(String id, {int? ms, bool failed = false}) => Server(
  id: id,
  name: id,
  kind: ServerKind.link,
  config: {'protocol': 'freedom'},
  pingMs: ms,
  pingFailed: failed,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'watchdog settings persist and invalid saved values are bounded',
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsStore();
      await settings.load();
      expect(settings.watchdogEnabled, isFalse);
      expect(settings.watchdogIntervalSeconds, 30);
      expect(settings.watchdogProxyUrl, kDefaultProbeUrl);
      expect(settings.watchdogCheckInternet, isTrue);
      expect(settings.watchdogInternetUrl, kDefaultProbeUrl);
      expect(settings.watchdogTimeoutSeconds, 6);
      expect(settings.watchdogFailures, 2);
      expect(settings.watchdogAutoSwitch, isTrue);
      expect(settings.watchdogRequireInternet, isTrue);
      expect(settings.watchdogCooldownSeconds, 60);
      expect(settings.watchdogCandidates, 0);
      expect(settings.watchdogHotSwap, isTrue);
      expect(settings.watchdogHotSwapIntervalSeconds, 300);

      settings.update((s) {
        s.watchdogEnabled = true;
        s.watchdogIntervalSeconds = 45;
        s.watchdogProxyUrl = 'https://example.com/204';
        s.watchdogCheckInternet = false;
        s.watchdogInternetUrl = 'https://1.1.1.1/';
        s.watchdogTimeoutSeconds = 10;
        s.watchdogFailures = 4;
        s.watchdogAutoSwitch = false;
        s.watchdogRequireInternet = false;
        s.watchdogCooldownSeconds = 120;
        s.watchdogCandidates = 5;
        s.watchdogHotSwap = false;
        s.watchdogHotSwapIntervalSeconds = 900;
      });

      final restored = SettingsStore();
      await restored.load();
      expect(restored.watchdogEnabled, isTrue);
      expect(restored.watchdogIntervalSeconds, 45);
      expect(restored.watchdogProxyUrl, 'https://example.com/204');
      expect(restored.watchdogCheckInternet, isFalse);
      expect(restored.watchdogInternetUrl, 'https://1.1.1.1/');
      expect(restored.watchdogTimeoutSeconds, 10);
      expect(restored.watchdogFailures, 4);
      expect(restored.watchdogAutoSwitch, isFalse);
      expect(restored.watchdogRequireInternet, isFalse);
      expect(restored.watchdogCooldownSeconds, 120);
      expect(restored.watchdogCandidates, 5);
      expect(restored.watchdogHotSwap, isFalse);
      expect(restored.watchdogHotSwapIntervalSeconds, 900);

      SharedPreferences.setMockInitialValues({
        'watchdogIntervalSeconds': 1,
        'watchdogProxyUrl': 'ftp://bad',
        'watchdogInternetUrl': 'not-a-url',
        'watchdogTimeoutSeconds': 999,
        'watchdogFailures': 0,
        'watchdogCooldownSeconds': -5,
        'watchdogCandidates': 5000,
        'watchdogHotSwapIntervalSeconds': 5,
      });
      final clamped = SettingsStore();
      await clamped.load();
      expect(clamped.watchdogIntervalSeconds, 5);
      expect(clamped.watchdogProxyUrl, kDefaultProbeUrl);
      expect(clamped.watchdogInternetUrl, kDefaultProbeUrl);
      expect(clamped.watchdogTimeoutSeconds, 60);
      expect(clamped.watchdogFailures, 1);
      expect(clamped.watchdogCooldownSeconds, 0);
      expect(clamped.watchdogCandidates, 1000);
      expect(clamped.watchdogHotSwapIntervalSeconds, 60);

      settings.dispose();
      restored.dispose();
      clamped.dispose();
    },
  );

  test('watchdog reports idle when disconnected and ok when healthy', () async {
    final settings = SettingsStore()..watchdogEnabled = true;
    var connected = false;
    final list = [_server('s1')];
    final wd = ConnectionWatchdog(
      settings: settings,
      isConnected: () => connected,
      currentServer: () => list.first,
      servers: () => list,
      activateServer: (_) async => true,
      onLog: (_, _) {},
      checkProxy: () async => const WatchdogProbeResult.ok(42),
      checkInternet: () async => const WatchdogProbeResult.ok(18),
    );
    addTearDown(wd.dispose);

    await wd.runCycle();
    expect(wd.snapshot.state, WatchdogState.idle);
    expect(wd.snapshot.proxyOk, isNull);

    connected = true;
    await wd.runCycle();
    expect(wd.snapshot.state, WatchdogState.ok);
    expect(wd.snapshot.proxyOk, isTrue);
    expect(wd.snapshot.proxyMs, 42);
    expect(wd.snapshot.internetOk, isTrue);
    expect(wd.snapshot.internetMs, 18);
    expect(wd.snapshot.checks, 1);
    expect(wd.snapshot.failures, 0);
  });

  test(
    'degraded -> noInternet leaves server alone when direct link is down',
    () async {
      final settings = SettingsStore()
        ..watchdogEnabled = true
        ..watchdogFailures = 2
        ..watchdogCheckInternet = true
        ..watchdogRequireInternet = true
        ..watchdogAutoSwitch = true
        // Probing at switch time, as before the pre-check existed.
        ..watchdogHotSwap = false;
      final list = [_server('a'), _server('b')];
      var activeId = 'a';
      var switched = false;
      final wd = ConnectionWatchdog(
        settings: settings,
        isConnected: () => true,
        currentServer: () => list.firstWhere((s) => s.id == activeId),
        servers: () => list,
        activateServer: (id) async {
          switched = true;
          activeId = id;
          return true;
        },
        onLog: (_, _) {},
        checkProxy: () async => const WatchdogProbeResult.fail('timed out'),
        checkInternet: () async =>
            const WatchdogProbeResult.fail('network unreachable'),
        probeCandidate: (_, _, _) async => 25,
      );
      addTearDown(wd.dispose);

      await wd.runCycle();
      expect(wd.snapshot.state, WatchdogState.degraded);
      expect(wd.snapshot.failures, 1);
      expect(switched, isFalse);

      await wd.runCycle();
      expect(wd.snapshot.state, WatchdogState.noInternet);
      expect(wd.snapshot.failures, 2);
      expect(switched, isFalse);
      expect(activeId, 'a');

      // Disabling requireInternet allows switching even without direct link.
      settings.watchdogRequireInternet = false;
      var proxyUpAfterSwitch = false;
      final wd2 = ConnectionWatchdog(
        settings: settings,
        isConnected: () => true,
        currentServer: () => list.firstWhere((s) => s.id == activeId),
        servers: () => list,
        activateServer: (id) async {
          activeId = id;
          proxyUpAfterSwitch = true;
          return true;
        },
        onLog: (_, _) {},
        checkProxy: () async => proxyUpAfterSwitch
            ? const WatchdogProbeResult.ok(33)
            : const WatchdogProbeResult.fail('timed out'),
        checkInternet: () async => const WatchdogProbeResult.fail('offline'),
        probeCandidate: (_, _, _) async => 30,
        settleDuration: const Duration(milliseconds: 50),
        settlePollInterval: const Duration(milliseconds: 10),
      );
      addTearDown(wd2.dispose);

      await wd2.runCycle();
      await wd2.runCycle();
      expect(activeId, 'b');
      expect(wd2.snapshot.state, WatchdogState.ok);
      expect(wd2.snapshot.switches, 1);
    },
  );

  test('auto-switch skips dead candidates, honors settle, enforces cooldown and ranks best-bet first', () async {
    var now = DateTime(2026, 12, 13, 12, 0, 0);
    final settings = SettingsStore()
      ..watchdogEnabled = true
      ..watchdogFailures = 2
      ..watchdogCooldownSeconds = 60
      ..watchdogAutoSwitch = true
      // Probing at switch time, as before the pre-check existed.
      ..watchdogHotSwap = false;
    final list = [
      _server('current', ms: 100),
      _server('slow-untried', ms: 250),
      _server('fast-dead-probe', ms: 20),
      _server('mid-bad-settle', ms: 50),
      _server('working', ms: 80),
    ];
    var activeId = 'current';
    final probed = <String>[];
    final notifications = <String>[];
    final healthyIds = <String>{'working'};

    final wd = ConnectionWatchdog(
      settings: settings,
      clock: () => now,
      isConnected: () => true,
      currentServer: () => list.firstWhere((s) => s.id == activeId),
      servers: () => list,
      activateServer: (id) async {
        activeId = id;
        return true;
      },
      onLog: (_, _) {},
      onNotify: notifications.add,
      checkProxy: () async => healthyIds.contains(activeId)
          ? const WatchdogProbeResult.ok(64)
          : const WatchdogProbeResult.fail('proxy down'),
      checkInternet: () async => const WatchdogProbeResult.ok(15),
      probeCandidate: (server, _, _) async {
        probed.add(server.id);
        if (server.id == 'fast-dead-probe') {
          throw const SocketException('refused');
        }
        return server.pingMs ?? 99;
      },
      settleDuration: const Duration(milliseconds: 25),
      settlePollInterval: const Duration(milliseconds: 10),
    );
    addTearDown(wd.dispose);

    // Failure 1 -> degraded
    await wd.runCycle();
    expect(wd.snapshot.state, WatchdogState.degraded);

    // Failure 2 -> switches: tries fast-dead-probe (probe fails),
    // mid-bad-settle (probe ok, settle fails), then working (succeeds!).
    await wd.runCycle();
    expect(probed, ['fast-dead-probe', 'mid-bad-settle', 'working']);
    expect(activeId, 'working');
    expect(wd.snapshot.state, WatchdogState.ok);
    expect(wd.snapshot.switches, 1);
    expect(wd.snapshot.failures, 0);
    expect(notifications, ['Watchdog switched to working']);

    // Now `working` dies within cooldown (30s < 60s): should NOT switch yet.
    now = now.add(const Duration(seconds: 30));
    healthyIds.remove('working');
    healthyIds.add('slow-untried');
    await wd.runCycle();
    expect(wd.snapshot.state, WatchdogState.degraded);
    await wd.runCycle();
    expect(wd.snapshot.state, WatchdogState.down);
    expect(wd.snapshot.message, contains('cooldown'));
    expect(activeId, 'working');

      // Advance past cooldown -> switches to slow-untried (untried beats previously bad!).
    probed.clear();
    now = now.add(const Duration(seconds: 35));
    await wd.runCycle();
    expect(probed.first, 'slow-untried');
    expect(activeId, 'slow-untried');
    expect(wd.snapshot.switches, 2);
  });

  group('anti-thrashing / non-stop switch loop protection', () {
    test(
      'caps live activations per switch pass and enforces cooldown after exhaustion',
      () async {
        var now = DateTime(2027, 1, 1, 12, 0, 0);
        final settings = SettingsStore()
          ..watchdogEnabled = true
          ..watchdogFailures = 1
          ..watchdogCooldownSeconds = 60
          ..watchdogCandidates = 0 // 0 = all servers in subscription
          ..watchdogHotSwap = true;
        final list = [
          _server('orig'),
          for (var i = 1; i <= 10; i++) _server('s$i', ms: 20 + i),
        ];
        var activeId = 'orig';
        final activated = <String>[];

        final wd = ConnectionWatchdog(
          settings: settings,
          clock: () => now,
          isConnected: () => true,
          currentServer: () => list.firstWhere((s) => s.id == activeId),
          servers: () => list,
          activateServer: (id) async {
            activated.add(id);
            activeId = id;
            return true;
          },
          onLog: (_, _) {},
          // All 10 candidates pass pre-check, but live tunnel probe fails
          // (e.g. probe URL blocked or local routing issue).
          checkProxy: () async => const WatchdogProbeResult.fail('timed out'),
          checkInternet: () async => const WatchdogProbeResult.ok(10),
          probeCandidate: (s, _, _) async => s.pingMs ?? 30,
          settleDuration: const Duration(milliseconds: 15),
          settlePollInterval: const Duration(milliseconds: 5),
        );
        addTearDown(wd.dispose);

        await wd.runScan();
        expect(wd.snapshot.ready, 10);

        // Single failing cycle must NOT cycle through all 10 verified configs:
        // stops after maxActivationAttempts (3) + restores orig.
        await wd.runCycle();
        expect(wd.snapshot.state, WatchdogState.exhausted);
        expect(activeId, 'orig');
        expect(activated, ['s1', 's2', 's3', 'orig']);

        // Next failing cycle within cooldown (20s < 60s) must NOT restart the storm.
        activated.clear();
        now = now.add(const Duration(seconds: 20));
        await wd.runCycle();
        expect(wd.snapshot.state, WatchdogState.down);
        expect(wd.snapshot.message, contains('cooldown'));
        expect(activated, isEmpty);
      },
    );

    test(
      'does not abandon a working config whose first post-switch probe is slow or while balancer is probing',
      () async {
        final settings = SettingsStore()
          ..watchdogEnabled = true
          ..watchdogFailures = 1
          ..watchdogHotSwap = false;
        final list = [
          _server('dead', ms: 10),
          _server('working-1', ms: 30),
          _server('working-2', ms: 40),
        ];
        var activeId = 'dead';
        final activated = <String>[];
        var checksOnWorking1 = 0;
        var coreProbing = false;

        final wd = ConnectionWatchdog(
          settings: settings,
          isConnected: () => true,
          currentServer: () => list.firstWhere((s) => s.id == activeId),
          servers: () => list,
          activateServer: (id) async {
            activated.add(id);
            activeId = id;
            if (id == 'working-1') coreProbing = true;
            return true;
          },
          isCoreProbing: () => coreProbing,
          onLog: (_, _) {},
          checkProxy: () async {
            if (activeId == 'working-1') {
              checksOnWorking1++;
              if (checksOnWorking1 == 1) {
                // First post-switch probe exceeds settleDuration while the
                // newly started balancer/core is warming up.
                await Future<void>.delayed(const Duration(milliseconds: 35));
                coreProbing = false;
                return const WatchdogProbeResult.fail('warming up');
              }
              return const WatchdogProbeResult.ok(28);
            }
            return const WatchdogProbeResult.fail('dead');
          },
          checkInternet: () async => const WatchdogProbeResult.ok(12),
          probeCandidate: (s, _, _) async => s.pingMs ?? 50,
          settleDuration: const Duration(milliseconds: 25),
          settlePollInterval: const Duration(milliseconds: 5),
        );
        addTearDown(wd.dispose);

        await wd.runCycle();
        // Must give working-1 its second probe and stay on it — never jumping to working-2.
        expect(activated, ['working-1']);
        expect(activeId, 'working-1');
        expect(wd.snapshot.state, WatchdogState.ok);
        expect(wd.snapshot.switches, 1);
      },
    );

    test(
      'anti-flap guard halts non-stop switching between working configs even with zero cooldown',
      () async {
        var now = DateTime(2027, 1, 1, 12, 0, 0);
        final settings = SettingsStore()
          ..watchdogEnabled = true
          ..watchdogFailures = 1
          ..watchdogCooldownSeconds = 0
          ..watchdogHotSwap = false;
        final list = [for (var i = 0; i < 6; i++) _server('s$i', ms: 20 + i)];
        var activeId = 's0';
        var settleOk = false;
        final activated = <String>[];

        final wd = ConnectionWatchdog(
          settings: settings,
          clock: () => now,
          isConnected: () => true,
          currentServer: () => list.firstWhere((s) => s.id == activeId),
          servers: () => list,
          activateServer: (id) async {
            activated.add(id);
            activeId = id;
            settleOk = true; // each switched config settles ok once...
            return true;
          },
          onLog: (_, _) {},
          checkProxy: () async {
            if (settleOk) {
              settleOk = false;
              return const WatchdogProbeResult.ok(25);
            }
            // ...then fails on the next health cycle (flapping!).
            return const WatchdogProbeResult.fail('flapping');
          },
          checkInternet: () async => const WatchdogProbeResult.ok(10),
          probeCandidate: (s, _, _) async => s.pingMs ?? 30,
          settleDuration: const Duration(milliseconds: 20),
          settlePollInterval: const Duration(milliseconds: 5),
        );
        addTearDown(wd.dispose);

        // Run 10 consecutive failing cycles spaced 15s apart (within 5m window).
        for (var i = 0; i < 10; i++) {
          now = now.add(const Duration(seconds: 15));
          await wd.runCycle();
        }

        // Circuit breaker stops switching after maxSwitchesPerWindow (4).
        expect(wd.snapshot.switches, 4);
        expect(activated.length, 4);
        expect(wd.snapshot.state, WatchdogState.down);
        expect(wd.snapshot.message, contains('pausing auto-switch'));

        // Once the flap window clears (5 minutes later), switching resumes.
        now = now.add(const Duration(minutes: 6));
        await wd.runCycle();
        expect(wd.snapshot.switches, 5);
        expect(wd.snapshot.state, WatchdogState.ok);

        // User manual intervention (kicked) also resets the flap counter.
        wd.kicked(delay: const Duration(hours: 1));
        for (var i = 0; i < 4; i++) {
          now = now.add(const Duration(seconds: 10));
          await wd.runCycle();
        }
        expect(wd.snapshot.switches, 9);
      },
    );

    test(
      'AppController settles on first working config after dead server failover with zero extra switches',
      () async {
        SharedPreferences.setMockInitialValues({});
        final settings = SettingsStore()
          ..watchdogEnabled = true
          ..watchdogFailures = 1
          ..watchdogCooldownSeconds = 0
          ..watchdogHotSwap = true;
        final app = AppController(
          core: FakeCore(),
          settings: settings,
          logs: LogStore(persist: false),
          enableSystemIntegration: false,
        );
        addTearDown(app.dispose);
        await app.init();
        app.importText(
          'vless://00000000-0000-4000-8000-000000000001@127.0.0.1:443#dead-node\n'
          'vless://00000000-0000-4000-8000-000000000002@127.0.0.1:443#work-1\n'
          'vless://00000000-0000-4000-8000-000000000003@127.0.0.1:443#work-2\n'
          'vless://00000000-0000-4000-8000-000000000004@127.0.0.1:443#work-3',
        );
        await app.connect();
        final deadId = app.selected!.id;

        // Wire a deterministic watchdog driving AppController's real failover callback.
        final wd = ConnectionWatchdog(
          settings: settings,
          isConnected: () => app.isConnected,
          currentServer: () => app.selected,
          servers: () => app.servers,
          activateServer: (id) async {
            await app.selectServer(id);
            return app.isConnected;
          },
          onLog: (_, _) {},
          checkProxy: () async => app.selected?.id == deadId
              ? const WatchdogProbeResult.fail('dead')
              : const WatchdogProbeResult.ok(32),
          checkInternet: () async => const WatchdogProbeResult.ok(11),
          probeCandidate: (s, _, _) async => s.id == deadId
              ? throw const SocketException('dead')
              : 30,
          settleDuration: const Duration(milliseconds: 25),
          settlePollInterval: const Duration(milliseconds: 5),
        );
        addTearDown(wd.dispose);

        await wd.runScan();
        await wd.runCycle();

        // Switched once away from dead-node onto a working server.
        expect(app.isConnected, isTrue);
        expect(app.selected!.id, isNot(deadId));
        final chosenId = app.selected!.id;
        expect(wd.snapshot.switches, 1);
        expect(wd.snapshot.state, WatchdogState.ok);

        // Subsequent health cycles stay rock-solid on chosenId with zero extra switches.
        for (var i = 0; i < 5; i++) {
          await wd.runCycle();
        }
        expect(app.selected!.id, chosenId);
        expect(wd.snapshot.switches, 1);
        expect(wd.snapshot.state, WatchdogState.ok);
      },
    );
  });

  test(
    'exhausted restores original server and respects candidate limit',
    () async {
      final settings = SettingsStore()
        ..watchdogEnabled = true
        ..watchdogFailures = 1
        ..watchdogCandidates = 1
        ..watchdogHotSwap = false;
      final list = [
        _server('orig'),
        _server('c1', ms: 30),
        _server('c2', ms: 40),
      ];
      var activeId = 'orig';
      final probed = <String>[];
      final activated = <String>[];

      final wd = ConnectionWatchdog(
        settings: settings,
        isConnected: () => true,
        currentServer: () => list.firstWhere((s) => s.id == activeId),
        servers: () => list,
        activateServer: (id) async {
          activated.add(id);
          activeId = id;
          return true;
        },
        onLog: (_, _) {},
        checkProxy: () async => const WatchdogProbeResult.fail('down'),
        checkInternet: () async => const WatchdogProbeResult.ok(10),
        probeCandidate: (server, _, _) async {
          probed.add(server.id);
          return 25; // passes probe, fails settle
        },
        settleDuration: const Duration(milliseconds: 20),
        settlePollInterval: const Duration(milliseconds: 10),
      );
      addTearDown(wd.dispose);

      await wd.runCycle();
      expect(probed, ['c1']); // capped by watchdogCandidates = 1
      expect(activated, [
        'c1',
        'orig',
      ]); // restored original after c1 failed settle
      expect(activeId, 'orig');
      expect(wd.snapshot.state, WatchdogState.exhausted);
    },
  );

  group('pre-check', () {
    /// Lets a pass started in the background by a health check finish.
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    test('a verified server is switched to without a new probe', () async {
      var now = DateTime(2026, 12, 13, 12, 0, 0);
      final settings = SettingsStore()
        ..watchdogEnabled = true
        ..watchdogFailures = 1;
      final list = [
        _server('a', ms: 100),
        _server('b', ms: 40),
        _server('c', ms: 10),
        _server('d'),
      ];
      var activeId = 'a';
      final healthy = <String>{'a'};
      final probed = <String>[];
      final logs = <String>[];

      final wd = ConnectionWatchdog(
        settings: settings,
        clock: () => now,
        isConnected: () => true,
        currentServer: () => list.firstWhere((s) => s.id == activeId),
        servers: () => list,
        activateServer: (id) async {
          activeId = id;
          return true;
        },
        onLog: (_, message) => logs.add(message),
        checkProxy: () async => healthy.contains(activeId)
            ? const WatchdogProbeResult.ok(50)
            : const WatchdogProbeResult.fail('proxy down'),
        checkInternet: () async => const WatchdogProbeResult.ok(12),
        probeCandidate: (server, _, _) async {
          probed.add(server.id);
          if (server.id == 'c') throw const SocketException('refused');
          return server.pingMs ?? 70;
        },
        settleDuration: const Duration(milliseconds: 20),
        settlePollInterval: const Duration(milliseconds: 10),
      );
      addTearDown(wd.dispose);

      // While the tunnel is healthy the other servers are tested: b and d
      // answer, c does not. The fastest of them is the first standby.
      await wd.runScan();
      expect(probed, unorderedEquals(['b', 'c', 'd']));
      expect(wd.snapshot.scanning, isFalse);
      expect(wd.snapshot.ready, 2);
      expect(wd.candidates().map((s) => s.id), ['b', 'd', 'c']);

      await wd.runCycle();
      expect(wd.snapshot.state, WatchdogState.ok);

      // a dies: b takes over at once, with no probe at switch time.
      healthy
        ..remove('a')
        ..add('b');
      probed.clear();
      await wd.runCycle();
      expect(probed, isEmpty);
      expect(activeId, 'b');
      expect(wd.snapshot.state, WatchdogState.ok);
      expect(wd.snapshot.switches, 1);
      expect(wd.snapshot.ready, 1);
      expect(
        logs.singleWhere((m) => m.contains('— switching')),
        'b verified 0s ago (40 ms) — switching',
      );

      // Two intervals later the results are too old to trust: d is probed
      // again before it takes over.
      now = now.add(const Duration(seconds: 601));
      healthy
        ..remove('b')
        ..add('d');
      probed.clear();
      await wd.runCycle();
      expect(probed, ['d']);
      expect(activeId, 'd');
      expect(wd.snapshot.switches, 2);
    });

    test(
      'a verified server that does not come up is skipped for the next',
      () async {
        final settings = SettingsStore()
          ..watchdogEnabled = true
          ..watchdogFailures = 1;
        final list = [
          _server('a'),
          _server('b', ms: 100),
          _server('c', ms: 30),
          _server('d'),
        ];
        var activeId = 'a';
        // Only b works once it is up: c starts, but its tunnel does not answer.
        final healthy = <String>{'b'};
        final activated = <String>[];
        final probed = <String>[];

        final wd = ConnectionWatchdog(
          settings: settings,
          isConnected: () => true,
          currentServer: () => list.firstWhere((s) => s.id == activeId),
          servers: () => list,
          activateServer: (id) async {
            activated.add(id);
            activeId = id;
            return true;
          },
          onLog: (_, _) {},
          checkProxy: () async => healthy.contains(activeId)
              ? const WatchdogProbeResult.ok(50)
              : const WatchdogProbeResult.fail('proxy down'),
          checkInternet: () async => const WatchdogProbeResult.ok(12),
          probeCandidate: (server, _, _) async {
            probed.add(server.id);
            return server.pingMs ?? 60;
          },
          settleDuration: const Duration(milliseconds: 20),
          settlePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(wd.dispose);

        await wd.runScan();
        probed.clear();
        await wd.runCycle();

        // c was the fastest, so it goes first; when its tunnel does not
        // answer, the next verified ones follow, still without a probe.
        expect(activated, ['c', 'd', 'b']);
        expect(probed, isEmpty);
        expect(wd.snapshot.switches, 1);
        expect(
          wd.candidates().map((s) => s.id),
          unorderedEquals(['a', 'c', 'd']),
        );
      },
    );

    test(
      'no pre-check without a direct link, or once it is switched off',
      () async {
        final settings = SettingsStore()
          ..watchdogEnabled = true
          ..watchdogFailures = 1;
        final list = [_server('a'), _server('b', ms: 40), _server('c')];
        var activeId = 'a';
        var online = false;
        var healthy = true;
        final probed = <String>[];
        final activated = <String>[];
        final logs = <String>[];
        var now = DateTime(2027, 1, 1);

        final wd = ConnectionWatchdog(
          settings: settings,
          clock: () => now = now.add(const Duration(milliseconds: 1)),
          isConnected: () => true,
          currentServer: () => list.firstWhere((s) => s.id == activeId),
          servers: () => list,
          activateServer: (id) async {
            activated.add(id);
            activeId = id;
            return true;
          },
          onLog: (_, message) => logs.add(message),
          checkProxy: () async => healthy || activeId == 'b'
              ? const WatchdogProbeResult.ok(50)
              : const WatchdogProbeResult.fail('proxy down'),
          checkInternet: () async => online
              ? const WatchdogProbeResult.ok(12)
              : const WatchdogProbeResult.fail('offline'),
          probeCandidate: (server, _, _) async {
            probed.add(server.id);
            return 44;
          },
          settleDuration: const Duration(milliseconds: 20),
          settlePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(wd.dispose);

        // Offline, every probe would fail and write the standby list off.
        await wd.runScan();
        expect(probed, isEmpty);
        expect(wd.snapshot.ready, 0);
        expect(logs, contains('no direct link, pre-check skipped'));

        online = true;
        settings.watchdogHotSwap = false;
        await wd.runScan();
        expect(probed, isEmpty);

        settings.watchdogHotSwap = true;
        await wd.runScan();
        expect(probed, unorderedEquals(['b', 'c']));
        expect(wd.snapshot.ready, 2);

        // Switched off again, every candidate is probed at switch time, and
        // only b passes the check once it is up.
        settings.watchdogHotSwap = false;
        healthy = false;
        probed.clear();
        await wd.runCycle();
        expect(probed, unorderedEquals(['b', 'c']));
        expect(activated.last, 'b');
        expect(activeId, 'b');
      },
    );

    test('a pass in flight is dropped when the connection changes', () async {
      final settings = SettingsStore()..watchdogEnabled = true;
      final list = [_server('a'), _server('b'), _server('c')];
      final gate = Completer<int>();

      final wd = ConnectionWatchdog(
        settings: settings,
        isConnected: () => true,
        currentServer: () => list.first,
        servers: () => list,
        activateServer: (_) async => true,
        onLog: (_, _) {},
        checkInternet: () async => const WatchdogProbeResult.ok(12),
        probeCandidate: (_, _, _) => gate.future,
      );
      addTearDown(wd.dispose);

      final pass = wd.runScan();
      await settle();
      expect(wd.snapshot.scanning, isTrue);

      wd.kicked();
      gate.complete(42);
      await pass;
      expect(wd.snapshot.scanning, isFalse);
      expect(wd.snapshot.ready, 0);
    });

    test('a pass runs by itself after a healthy check once due', () async {
      var now = DateTime(2026, 12, 13, 12, 0, 0);
      final settings = SettingsStore()..watchdogEnabled = true;
      final list = [_server('a'), _server('b'), _server('c'), _server('d')];
      var healthy = true;
      final probed = <String>[];

      final wd = ConnectionWatchdog(
        settings: settings,
        clock: () => now,
        isConnected: () => true,
        currentServer: () => list.first,
        servers: () => list,
        activateServer: (_) async => true,
        onLog: (_, _) {},
        checkProxy: () async => healthy
            ? const WatchdogProbeResult.ok(50)
            : const WatchdogProbeResult.fail('proxy down'),
        checkInternet: () async => const WatchdogProbeResult.ok(12),
        probeCandidate: (server, _, _) async {
          probed.add(server.id);
          return 50;
        },
      );
      addTearDown(wd.dispose);

      // The first healthy check is followed by a pass.
      await wd.runCycle();
      await settle();
      expect(probed, unorderedEquals(['b', 'c', 'd']));
      expect(wd.snapshot.ready, 3);
      expect(wd.snapshot.scanning, isFalse);

      // Not due again until the interval has passed...
      probed.clear();
      await wd.runCycle();
      await settle();
      expect(probed, isEmpty);

      // ...and not while the tunnel is down, even when it is.
      healthy = false;
      now = now.add(const Duration(seconds: 300));
      await wd.runCycle();
      await settle();
      expect(probed, isEmpty);

      healthy = true;
      await wd.runCycle();
      await settle();
      expect(probed, unorderedEquals(['b', 'c', 'd']));
    });
  });

  test(
    'pause holds off checks and kicked resets failure streak / aborts switch',
    () async {
      final settings = SettingsStore()
        ..watchdogEnabled = true
        ..watchdogFailures = 2;
      final list = [_server('a'), _server('b')];
      var activeId = 'a';
      var checksRun = 0;
      final probeGate = Completer<int>();
      final logs = <String>[];

      final wd = ConnectionWatchdog(
        settings: settings,
        isConnected: () => true,
        currentServer: () => list.firstWhere((s) => s.id == activeId),
        servers: () => list,
        activateServer: (id) async {
          activeId = id;
          return true;
        },
        onLog: (LogLevel _, String m) => logs.add(m),
        checkProxy: () async {
          checksRun++;
          return const WatchdogProbeResult.fail('down');
        },
        checkInternet: () async => const WatchdogProbeResult.ok(10),
        probeCandidate: (_, _, _) => probeGate.future,
      );
      addTearDown(wd.dispose);

      wd.pause();
      await wd.runCycle();
      expect(checksRun, 0);
      expect(wd.paused, isTrue);

      wd.resume();
      expect(wd.paused, isFalse);

      await wd.runCycle();
      expect(wd.snapshot.failures, 1);

      // kicked clears failure streak before threshold is reached.
      wd.kicked(delay: const Duration(hours: 1));
      expect(wd.snapshot.failures, 0);

      // Trigger switch and abort it mid-probe via kicked().
      await wd.runCycle();
      final switching = wd.runCycle();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(wd.snapshot.state, WatchdogState.switching);

      wd.kicked(delay: const Duration(hours: 1));
      probeGate.complete(20);
      await switching;
      expect(activeId, 'a'); // user abort prevented switch to b
    },
  );

  testWidgets('home toolbar menu and settings screen control watchdog', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    late Directory root;
    late AppController app;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('rentgen-wd-ui-');
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();
      await Storage(paths.stateFile)
          .flush(StoredState(selectedId: 'a', servers: [_server('a', ms: 40)]));
      app = AppController(
        paths: paths,
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      await app.init();
    });

    try {
      tester.view.physicalSize = const Size(1200, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      var openedSettings = false;
      // The sidebar carries the connection and watchdog cards on every page.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Sidebar(section: AppSection.home, app: app, onSelect: (_) {}),
                Expanded(
                  child: HomeScreen(
                    app: app,
                    onOpenSettings: () => openedSettings = true,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('sidebar-watchdog')), findsOneWidget);
      expect(find.text('Watchdog · Idle'), findsOneWidget);
      expect(find.textContaining('Watching'), findsNothing);

      await tester.tap(find.byTooltip('Watchdog · Off'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Turn watchdog on'));
      await tester.pump();

      expect(app.settings.watchdogEnabled, isTrue);
      expect(find.text('Watchdog · Idle'), findsOneWidget);

      await tester.tap(find.byTooltip('Watchdog · Idle (disconnected)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Watchdog settings…'));
      await tester.pump();
      expect(openedSettings, isTrue);

      // Turn off via Settings screen and verify all watchdog settings exist.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(body: SettingsScreen(app: app)),
        ),
      );
      await tester.pump();

      expect(find.text('WATCHDOG'), findsOneWidget);
      expect(find.text('Watch the connection'), findsOneWidget);
      expect(find.text('Proxy check URL'), findsOneWidget);
      expect(find.text('Only switch while direct link works'), findsOneWidget);

      // WATCHDOG sits directly under CONNECTION in the left column, not beside it.
      final connectionTop = tester.getTopLeft(find.text('CONNECTION'));
      final pingTop = tester.getTopLeft(find.text('PING'));
      final watchdogTop = tester.getTopLeft(find.text('WATCHDOG'));
      expect(pingTop.dx, greaterThan(connectionTop.dx));
      expect(watchdogTop.dx, closeTo(connectionTop.dx, 1));
      expect(watchdogTop.dy, greaterThan(connectionTop.dy));

      final toggle = find.bySemanticsLabel('Watch the connection').last;
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pump();
      expect(app.settings.watchdogEnabled, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await app.shutdown();
        app.dispose();
        await root.delete(recursive: true);
      });
    }
  });

  testWidgets(
    'status panel shows direct and proxied ping without "Watching" when active',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late AppController app;
      late ServerSocket directServer;
      late ServerSocket socksServer;

      await tester.runAsync(() async {
        directServer = await ServerSocket.bind('127.0.0.1', 0);
        directServer.listen((socket) async {
          final input = StreamIterator(socket.expand((b) => b));
          try {
            var req = '';
            while (!req.endsWith('\r\n\r\n') && await input.moveNext()) {
              req += String.fromCharCode(input.current);
            }
            socket.add('HTTP/1.1 204 No Content\r\n\r\n'.codeUnits);
            await socket.flush();
          } finally {
            socket.destroy();
            await input.cancel();
          }
        });

        socksServer = await ServerSocket.bind('127.0.0.1', 0);
        socksServer.listen((socket) async {
          final input = StreamIterator(socket.expand((b) => b));
          Future<List<int>> read(int n) async {
            final out = <int>[];
            for (var i = 0; i < n; i++) {
              if (!await input.moveNext()) throw StateError('closed');
              out.add(input.current);
            }
            return out;
          }

          try {
            await read(3);
            socket.add([5, 0]);
            await socket.flush();
            final connect = await read(5);
            await read(connect[4] + 2);
            socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 80]);
            await socket.flush();
            var req = '';
            while (!req.endsWith('\r\n\r\n')) {
              req += String.fromCharCode((await read(1)).single);
            }
            socket.add('HTTP/1.1 204 No Content\r\n\r\n'.codeUnits);
            await socket.flush();
          } finally {
            socket.destroy();
            await input.cancel();
          }
        });

        final settings = SettingsStore()
          ..socksPort = socksServer.port
          ..watchdogEnabled = true
          ..watchdogProxyUrl = 'http://127.0.0.1:${directServer.port}/proxy'
          ..watchdogInternetUrl = 'http://127.0.0.1:${directServer.port}/direct'
          ..watchdogCheckInternet = true;
        app = AppController(
          core: FakeCore(),
          settings: settings,
          logs: LogStore(persist: false),
          enableSystemIntegration: false,
        );
        await app.init();
        app.importText(
          'vless://00000000-0000-4000-8000-000000000001@127.0.0.1:443#a',
        );
        await app.connect();
        await app.watchdog.runCycle();
        // A healthy check starts a pre-check pass in the background (there
        // is no core to probe with here); let it finish before rendering.
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: Sidebar(
                section: AppSection.home,
                app: app,
                onSelect: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();

        // On and connected: the two probes and the countdown, no "Watching".
        expect(find.text('Watchdog'), findsOneWidget);
        expect(find.textContaining('Watching'), findsNothing);
        expect(find.textContaining('Watchdog · Idle'), findsNothing);
        expect(find.text('Direct'), findsOneWidget);
        expect(find.text('Proxy'), findsOneWidget);
        expect(find.textContaining(RegExp(r'^\d+ ms$')), findsNWidgets(2));
        expect(find.text('Next check'), findsOneWidget);
        // The standby row is there, empty until a pre-check has run.
        expect(find.text('Standby'), findsOneWidget);
        expect(find.text('none'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await app.shutdown();
          app.dispose();
          await socksServer.close();
          await directServer.close();
        });
      }
    },
  );
}
