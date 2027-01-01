import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/android_core.dart';
import 'package:rentgen/core/geo.dart';
import 'package:rentgen/core/native_tun.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/models/core_activity.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';

import 'support/fake_core.dart';

class _FakeTunSession extends NativeTunSession {
  _FakeTunSession(void Function(String) onLine) : super(onLine: onLine);
  final _fakeExit = Completer<int>();
  bool started = false;
  bool stopped = false;

  @override
  Future<int> get exitCode => _fakeExit.future;

  @override
  Future<void> start(Map<String, dynamic> config) async {
    started = true;
    onLine('rentgen-tun: started');
  }

  @override
  Future<void> stop() async {
    stopped = true;
    if (!_fakeExit.isCompleted) _fakeExit.complete(0);
  }

  void simulateCrash() {
    if (!_fakeExit.isCompleted) _fakeExit.complete(1);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  group('AppController connection lifecycle & crash recovery', () {
    test('connect guards, start failures, toggleConnection, connectTo, and server switch', () async {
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

      final toasts = <String>[];
      final sub = app.messages.listen(toasts.add);
      addTearDown(sub.cancel);

      // Connecting with zero servers stays disconnected with toast.
      await app.connect();
      expect(app.status, ConnectionStatus.disconnected);
      expect(toasts.last, contains('Add a subscription or server'));

      app.importText(
        'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#Node-1\n'
        'vless://00000000-0000-4000-8000-000000000002@2.2.2.2:443#Node-2',
      );
      expect(app.servers, hasLength(2));

      // Simulated start error returns cleanly to disconnected.
      core.failStart = true;
      await app.connect();
      expect(app.status, ConnectionStatus.disconnected);
      expect(toasts.last, contains('Connection failed'));

      // toggleConnection connects, selectServer reconnects, toggleConnection disconnects.
      core.failStart = false;
      await app.toggleConnection();
      expect(app.isConnected, isTrue);
      expect(core.startCount, 2);

      await app.selectServer(app.servers[1].id);
      expect(app.selected!.id, app.servers[1].id);
      expect(app.isConnected, isTrue);
      expect(core.startCount, 3);

      await app.toggleConnection();
      expect(app.status, ConnectionStatus.disconnected);

      // connectTo selects and connects in one call.
      await app.connectTo(app.servers[0].id);
      expect(app.selected!.id, app.servers[0].id);
      expect(app.isConnected, isTrue);
    });

    test('core crash respects reconnectAutomatically=false and retries when true', () async {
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
      app.importText('vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#Node-1');

      // With reconnectAutomatically = false, a crash stays disconnected.
      app.settings.update((s) => s.reconnectAutomatically = false);
      await app.connect();
      expect(app.isConnected, isTrue);

      core.emitCrash(1);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(app.status, ConnectionStatus.disconnected);
      expect(core.startCount, 1);

      // With reconnectAutomatically = true, a crash restarts Xray after 1s backoff.
      app.settings.update((s) => s.reconnectAutomatically = true);
      await app.connect();
      final startsBefore = core.startCount;
      core.emitCrash(1);
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(app.isConnected, isTrue);
      expect(core.startCount, startsBefore + 1);
    });

    test('Android explicit disconnect (crash code 0) does NOT auto-reconnect', () async {
      const channel = MethodChannel('rentgen/android_vpn');
      var running = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'start':
                running = true;
                return null;
              case 'stop':
                running = false;
                return null;
              case 'status':
                return {'running': running, 'starting': false};
              case 'logs':
                return '';
              default:
                return null;
            }
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      SharedPreferences.setMockInitialValues({});
      final core = AndroidXrayCore(channel: channel);
      final app = AppController(
        core: core,
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(app.dispose);
      await app.init();
      app.settings.update((s) => s.reconnectAutomatically = true);
      app.importText('vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#Node-1');
      await app.connect();
      expect(app.isConnected, isTrue);

      // User taps Disconnect in Android notification -> native status becomes running=false without error -> exit 0.
      running = false;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(app.status, ConnectionStatus.disconnected);
    });
  });

  group('AppController server & subscription CRUD', () {
    test('server import dedup, favorite, updateServerConfig validation, and active delete', () async {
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

      final link = 'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#MyNode';
      final first = app.importText(link);
      final second = app.importText(link);
      expect(first.added, 1);
      expect(second.added, 1);
      expect(app.servers, hasLength(2));
      expect(app.servers[0].id, isNot(app.servers[1].id));

      final id0 = app.servers[0].id;
      app.toggleFavorite(id0);
      expect(app.byId(id0)!.favorite, isTrue);

      // Invalid edits throw FormatException
      await expectLater(app.updateServerConfig(id0, '[]'), throwsFormatException);
      await expectLater(app.updateServerConfig(id0, '{"settings":{}}'), throwsFormatException);

      // Valid edit while connected updates config and triggers reconnect
      await app.connect();
      final startsBefore = core.startCount;
      await app.updateServerConfig(
        id0,
        jsonEncode({'protocol': 'vless', 'settings': {'address': '9.9.9.9', 'port': 443, 'id': 'u'}}),
      );
      expect(app.byId(id0)!.edited, isTrue);
      expect(core.startCount, startsBefore + 1);

      // Deleting currently connected server disconnects and falls back to remaining server
      await app.deleteServer(id0);
      expect(app.status, ConnectionStatus.disconnected);
      expect(app.servers, hasLength(1));
      expect(app.selected!.id, app.servers.single.id);

      // Also validate JSON-kind server requires "outbounds"
      app.importText(jsonEncode({
        'remarks': 'JsonProfile',
        'outbounds': [{'tag': 'proxy', 'protocol': 'vless', 'settings': {'address': '1.2.3.4', 'port': 443, 'id': 'u'}}],
      }));
      final jsonId = app.servers.last.id;
      await expectLater(app.updateServerConfig(jsonId, '{"log":{}}'), throwsFormatException);
    });

    test('subscription add, settings edit, rename, refresh preserving favorites, and remove', () async {
      var version = 1;
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(server.close);
      server.listen((req) async {
        req.response.headers.set('profile-title', 'base64:${base64.encode(utf8.encode('FastSub'))}');
        req.response.headers.set('profile-update-interval', '6');
        req.response.headers.set('subscription-userinfo', 'upload=100; download=200; total=1000; expire=1900000000');
        req.response.write(
          'vless://00000000-0000-4000-8000-000000000001@1.1.1.$version:443#SubNodeA\n'
          'vless://00000000-0000-4000-8000-000000000002@2.2.2.$version:443#SubNodeB\n',
        );
        await req.response.close();
      });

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

      // deviceId is generated once and stays stable.
      final devId = app.deviceId;
      expect(devId, hasLength(16));
      expect(app.deviceId, devId);

      // Invalid URL rejected.
      await expectLater(app.addSubscription('ftp://bad'), throwsFormatException);

      final url = 'http://127.0.0.1:${server.port}/sub';
      final imported = await app.addSubscription(url);
      expect(imported.added, 2);
      expect(app.subscriptions, hasLength(1));
      final sub = app.subscriptions.single;
      expect(sub.name, 'FastSub');
      expect(sub.updateIntervalHours, 6);
      expect(sub.total, 1000);

      // Mark first server favorite, refresh subscription, ensure favorite is preserved!
      final firstId = app.servers.first.id;
      app.toggleFavorite(firstId);
      version = 2;
      await app.updateSubscriptions();
      expect(app.byId(firstId)!.favorite, isTrue);

      // Validate updateSubscriptionSettings error checks + valid save
      expect(app.updateSubscriptionSettings('missing', name: 'X', url: url), isNotNull);
      expect(app.updateSubscriptionSettings(sub.id, name: '  ', url: url), isNotNull);
      expect(app.updateSubscriptionSettings(sub.id, name: 'X', url: 'not-a-url'), isNotNull);
      expect(
        app.updateSubscriptionSettings(sub.id, name: 'Renamed', url: url, headers: {'X-Test': '1'}),
        isNull,
      );
      expect(app.subscriptionById(sub.id)!.name, 'Renamed');

      app.renameSubscription(sub.id, 'FinalName');
      expect(app.subscriptionById(sub.id)!.name, 'FinalName');

      // Connect to a server in this subscription, then remove subscription -> disconnects cleanly.
      await app.connect();
      expect(app.isConnected, isTrue);
      await app.removeSubscription(sub.id);
      expect(app.isConnected, isFalse);
      expect(app.subscriptions, isEmpty);
      expect(app.servers, isEmpty);
    });
  });

  group('AppController settings reconnect, TUN session, balancer exit refresh, and Android widget sync', () {
    test('debounced settings change reconnects, TUN session starts/exits cleanly, and balancer switch refreshes exit IP', () async {
      SharedPreferences.setMockInitialValues({});
      final core = FakeCore();
      final exitLookups = <int>[];
      _FakeTunSession? tunSession;

      final root = await Directory.systemTemp.createTemp('rentgen-ac-');
      addTearDown(() => root.delete(recursive: true));
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();
      await paths.coreDir.create(recursive: true);
      await File(paths.xrayBinary).writeAsString('stub');

      final app = AppController(
        core: core,
        paths: paths,
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
        lookupExit: ({int? proxyPort}) async {
          exitLookups.add(proxyPort ?? 0);
          return IpGeo(ip: '203.0.113.${exitLookups.length}', lat: 52.37, lon: 4.9, countryCode: 'NL', city: 'Amsterdam');
        },
        createTunSession: (onLine) => tunSession = _FakeTunSession(onLine),
      );
      addTearDown(app.dispose);
      await app.init();
      app.importText('vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#Node-1');
      await app.connect();
      final starts1 = core.startCount;

      // Changing blockAds triggers debounced reconnect (~700ms).
      app.settings.update((s) => s.blockAds = !s.blockAds);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(core.startCount, starts1 + 1);

      // Balancer outbound switch triggers exit IP lookup.
      const balancers = [
        BalancerInfo(tag: 'bal', selectors: ['p-'], strategy: 'leastPing'),
      ];
      core.emitActivity(
        const CoreActivity(
          running: true,
          balancers: balancers,
          activeOutbound: 'p-1',
        ),
      );
      core.emitActivity(
        const CoreActivity(
          running: true,
          balancers: balancers,
          activeOutbound: 'p-2',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(exitLookups, isNotEmpty);
      expect(app.exitIp, '203.0.113.1');

      // Switching mode to TUN starts NativeTunSession, and TUN exit disconnects cleanly.
      app.settings.update((s) => s.mode = ConnectionMode.tun);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(tunSession?.started, isTrue);
      expect(app.isConnected, isTrue);

      tunSession!.simulateCrash();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(app.status, ConnectionStatus.disconnected);
    });

    test('syncFromAndroidWidget reconciles background widget selection and VPN state', () async {
      const channel = MethodChannel('rentgen/android_vpn');
      var activeOnSystem = false;
      Map<String, dynamic> pendingEvent = {};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'status':
                return {'running': activeOnSystem, 'starting': false};
              case 'consumeWidgetEvent':
                final ev = pendingEvent;
                pendingEvent = {};
                return ev;
              case 'logs':
                return '';
              case 'start':
                activeOnSystem = true;
                return null;
              case 'stop':
                activeOnSystem = false;
                return null;
              default:
                return null;
            }
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      SharedPreferences.setMockInitialValues({});
      final app = AppController(
        core: AndroidXrayCore(channel: channel),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(app.dispose);
      await app.init();
      app.importText(
        'vless://00000000-0000-4000-8000-000000000001@1.1.1.1:443#S1\n'
        'vless://00000000-0000-4000-8000-000000000002@2.2.2.2:443#S2',
      );
      final id2 = app.servers[1].id;

      // Widget switched to S2 and started VPN while app was backgrounded.
      activeOnSystem = true;
      pendingEvent = {'selectedId': id2, 'action': ''};
      await app.syncFromAndroidWidget();
      expect(app.selected!.id, id2);
      expect(app.isConnected, isTrue);

      // Widget disconnected VPN while app was backgrounded.
      activeOnSystem = false;
      await app.syncFromAndroidWidget();
      expect(app.status, ConnectionStatus.disconnected);
    });

    test('NativeTunSession starts, monitors unexpected disconnect, and stops cleanly', () async {
      const vpnChannel = MethodChannel('rentgen/vpn');
      var state = 'disconnected';
      var available = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(vpnChannel, (call) async {
            switch (call.method) {
              case 'availability':
                return available
                    ? {'available': true}
                    : {'available': false, 'reason': 'Unsigned build'};
              case 'start':
                state = 'connected';
                return null;
              case 'stop':
                state = 'disconnected';
                return null;
              case 'status':
                return {'status': state};
              default:
                return null;
            }
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(vpnChannel, null),
      );

      final lines = <String>[];
      final unavailable = NativeTunSession(
        onLine: lines.add,
        channel: vpnChannel,
        pollInterval: const Duration(milliseconds: 20),
      );
      await expectLater(unavailable.start({}), throwsStateError);

      available = true;
      final session = NativeTunSession(
        onLine: lines.add,
        channel: vpnChannel,
        pollInterval: const Duration(milliseconds: 20),
      );
      await session.start({'inbounds': []});
      expect(session.isRunning, isTrue);

      // Unexpected disconnect detected by monitor completes exitCode cleanly.
      state = 'disconnected';
      expect(await session.exitCode.timeout(const Duration(seconds: 1)), 0);
      expect(session.isRunning, isFalse);

      // Explicit stop completes exitCode with 0.
      final session2 = NativeTunSession(
        onLine: lines.add,
        channel: vpnChannel,
        pollInterval: const Duration(milliseconds: 20),
      );
      await session2.start({'inbounds': []});
      await session2.stop();
      expect(await session2.exitCode.timeout(const Duration(seconds: 1)), 0);
      expect(session2.isRunning, isFalse);
    });
  });
}
