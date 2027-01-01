import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/android_core.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/watchdog.dart';
import 'package:rentgen/models/log_entry.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/state/storage.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/settings/settings_screen.dart';
import 'package:rentgen/ui/shell/app_shell.dart';
import 'package:rentgen/ui/shell/sidebar.dart';
import 'package:rentgen/ui/widgets/controls.dart';

import 'support/fake_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidXrayCore', () {
    const channel = MethodChannel('rentgen/android_vpn');
    late List<MethodCall> calls;
    late bool nativeRunning;
    late String? nativeError;
    late String? pingResponse;

    setUp(() {
      calls = [];
      nativeRunning = false;
      nativeError = null;
      pingResponse = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'start':
                nativeRunning = true;
                return null;
              case 'stop':
                nativeRunning = false;
                return null;
              case 'status':
                return {
                  'running': nativeRunning,
                  'starting': false,
                  'error': nativeError,
                };
              case 'logs':
                return '';
              case 'xrayVersion':
                return '26.12.31';
              case 'pingBatch':
                return pingResponse;
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('start injects tun inbound, normalizes legacy vnext, and stops cleanly', () async {
      final core = AndroidXrayCore(channel: channel);
      final config = {
        'inbounds': [
          {'tag': 'socks', 'protocol': 'socks', 'port': 10808, 'listen': '127.0.0.1'},
        ],
        'outbounds': [
          {
            'tag': 'proxy',
            'protocol': 'vless',
            'settings': {
              'vnext': [
                {
                  'address': 'example.com',
                  'port': 443,
                  'users': [
                    {'id': '11111111-1111-1111-1111-111111111111', 'encryption': 'none'},
                  ],
                },
              ],
            },
          },
        ],
      };

      await core.start(
        config,
        readyPort: 10808,
        metricsPort: 11111,
        serverName: 'Frankfurt',
      );
      expect(core.isRunning, isTrue);
      expect(await core.xrayVersion(), '26.12.31');
      expect(await core.isActiveOnSystem(), isTrue);

      final startCall = calls.firstWhere((c) => c.method == 'start');
      final args = (startCall.arguments as Map).cast<String, dynamic>();
      expect(args['serverName'], 'Frankfurt');

      final sent = jsonDecode(args['config'] as String) as Map<String, dynamic>;
      final inbounds = (sent['inbounds'] as List).cast<Map<String, dynamic>>();
      expect(inbounds.first['protocol'], 'tun');
      expect(inbounds.first['tag'], 'tun');
      expect((inbounds.first['settings'] as Map)['name'], 'tun0');

      final outbound = ((sent['outbounds'] as List).first as Map).cast<String, dynamic>();
      final settings = (outbound['settings'] as Map).cast<String, dynamic>();
      expect(settings.containsKey('vnext'), isFalse);
      expect(settings['address'], 'example.com');
      expect(settings['port'], 443);

      await core.stop();
      expect(core.isRunning, isFalse);
      expect(calls.any((c) => c.method == 'stop'), isTrue);
    });

    test('pingBatch parses libXray results including errors', () async {
      pingResponse = jsonEncode({
        'success': true,
        'data': {
          'results': [
            {'success': true, 'delay': 124, 'error': ''},
            {'success': false, 'delay': 0, 'error': 'i/o timeout'},
          ],
        },
      });
      final core = AndroidXrayCore(channel: channel);
      final servers = [
        Server(
          id: 's1',
          name: 'DE',
          kind: ServerKind.link,
          config: {'protocol': 'freedom'},
        ),
        Server(
          id: 's2',
          name: 'NL',
          kind: ServerKind.link,
          config: {'protocol': 'freedom'},
        ),
      ];

      final res = await core.pingBatch(servers, timeoutSeconds: 5);
      expect(res, hasLength(2));
      expect(res[0].ok, isTrue);
      expect(res[0].delayMs, 124);
      expect(res[1].ok, isFalse);
      expect(res[1].delayMs, isNull);
      expect(res[1].error, 'i/o timeout');

      final batchError = AndroidXrayCore.parseAndroidPingBatchResponse(
        jsonEncode({'success': false, 'error': 'bad request'}),
        2,
      );
      expect(batchError.every((r) => !r.ok && r.error == 'bad request'), isTrue);

      final timeoutParsed = AndroidXrayCore.parseAndroidPingBatchResponse(
        jsonEncode({
          'success': true,
          'data': {
            'results': [
              {'success': false, 'delay': 11000, 'error': ''},
              {'success': true, 'delay': 0, 'error': ''},
            ],
          },
        }),
        2,
      );
      expect(timeoutParsed[0].ok, isFalse);
      expect(timeoutParsed[0].error, 'Timeout');
      expect(timeoutParsed[1].ok, isTrue);
      expect(timeoutParsed[1].delayMs, 1);
    });

    test('pingBatch enforces libXray 5-config max batch size and sets outboundTag', () async {
      final batchSizes = <int>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'pingBatch') {
              final configs = (call.arguments as Map)['configs'] as List;
              batchSizes.add(configs.length);
              expect(configs.length, lessThanOrEqualTo(5));
              return jsonEncode({
                'success': true,
                'data': {
                  'results': [
                    for (var i = 0; i < configs.length; i++)
                      {'success': true, 'delay': 50 + i, 'error': ''},
                  ],
                },
              });
            }
            return null;
          });

      final core = AndroidXrayCore(channel: channel);
      final servers = [
        for (var i = 0; i < 7; i++)
          Server(
            id: 's$i',
            name: 'Node $i',
            kind: ServerKind.json,
            config: {
              'outbounds': [
                {'tag': 'direct', 'protocol': 'freedom'},
                {
                  'tag': 'real-proxy-$i',
                  'protocol': 'vless',
                  'settings': {
                    'vnext': [
                      {
                        'address': 'node$i.example.com',
                        'port': 443,
                        'users': [
                          {'id': '11111111-1111-1111-1111-111111111111'},
                        ],
                      },
                    ],
                  },
                },
              ],
            },
          ),
      ];

      final item = AndroidXrayCore.buildAndroidPingItem(servers.first);
      expect(item['outboundTag'], 'real-proxy-0');
      final decoded = jsonDecode(item['xrayJson'] as String) as Map<String, dynamic>;
      expect(decoded.containsKey('inbounds'), isFalse);

      final res = await core.pingBatch(servers);
      expect(batchSizes, [5, 2]);
      expect(res, hasLength(7));
      expect(res.every((r) => r.ok), isTrue);
    });

    test('syncWidgetState and consumeWidgetEvent round-trip cleanly', () async {
      Map<String, dynamic>? synced;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'syncWidgetState') {
              synced = (call.arguments as Map).cast<String, dynamic>();
              return null;
            }
            if (call.method == 'consumeWidgetEvent') {
              return {'selectedId': 'srv-2', 'action': 'connect'};
            }
            return null;
          });

      final core = AndroidXrayCore(channel: channel);
      await core.syncWidgetState(
        status: 'connected',
        selectedId: 'srv-1',
        selectedName: 'Amsterdam',
        selectedCountry: 'NL',
        selectedStack: 'VLESS · WS · TLS',
        selectedPingMs: 92,
        exitIp: '104.28.251.138',
        coreSummary: 'proxy-9 · 173 ms',
        serversJson: '[{"id":"srv-1","name":"Amsterdam"}]',
        configs: {'srv-1': '{"inbounds":[]}'},
      );
      expect(synced?['status'], 'connected');
      expect(synced?['selectedId'], 'srv-1');
      expect(synced?['exitIp'], '104.28.251.138');
      expect((synced?['configs'] as Map)['srv-1'], '{"inbounds":[]}');

      final ev = await core.consumeWidgetEvent();
      expect(ev.selectedId, 'srv-2');
      expect(ev.action, 'connect');
    });

    test('dynamicColors reads Android 12+ Monet tokens and handles null', () async {
      Map<String, int>? payload = {
        'accent1_200': 0xFFFFB787,
        'accent1_800': 0xFF4F2500,
        'accent1_700': 0xFF703800,
        'accent1_100': 0xFFFFDCC5,
        'accent2_700': 0xFF5A4131,
        'accent2_100': 0xFFFFDCC5,
        'neutral1_900': 0xFF201A17,
        'neutral1_800': 0xFF362F2B,
        'neutral1_100': 0xFFEDE0DA,
        'neutral2_200': 0xFFD7C2B9,
        'neutral2_300': 0xFFBBAA9F,
        'neutral2_400': 0xFF9F8D84,
        'neutral2_600': 0xFF6B5B53,
        'neutral2_700': 0xFF52443C,
        'neutral2_800': 0xFF3B2E27,
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'dynamicColors') return payload;
            return null;
          });

      final core = AndroidXrayCore(channel: channel);
      final colors = await core.dynamicColors();
      expect(colors, isNotNull);
      expect(colors!['accent1_200'], 0xFFFFB787);

      payload = null;
      expect(await core.dynamicColors(), isNull);
    });

    test('installedApps parses list and start/syncWidgetState forward split tunneling', () async {
      Map<String, dynamic>? startArgs;
      Map<String, dynamic>? synced;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'installedApps':
                return [
                  {
                    'packageName': 'org.telegram.messenger',
                    'label': 'Telegram',
                    'isSystem': false,
                    'hasLauncher': true,
                  },
                  {
                    'packageName': 'com.android.vending',
                    'label': '',
                    'isSystem': true,
                    'hasLauncher': true,
                  },
                  {'packageName': '', 'label': 'Ignored'},
                ];
              case 'start':
                startArgs = (call.arguments as Map).cast<String, dynamic>();
                return null;
              case 'syncWidgetState':
                synced = (call.arguments as Map).cast<String, dynamic>();
                return null;
              case 'status':
                return {'running': true, 'starting': false};
              case 'logs':
                return '';
              default:
                return null;
            }
          });

      final core = AndroidXrayCore(channel: channel);
      final apps = await core.installedApps();
      expect(apps, hasLength(2));
      expect(apps[0].packageName, 'org.telegram.messenger');
      expect(apps[0].label, 'Telegram');
      expect(apps[0].isSystem, isFalse);
      expect(apps[1].packageName, 'com.android.vending');
      expect(apps[1].label, 'com.android.vending');
      expect(apps[1].isSystem, isTrue);

      await core.start(
        {
          'inbounds': [
            {'tag': 'socks', 'protocol': 'socks', 'port': 10808, 'listen': '127.0.0.1'},
          ],
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'freedom'},
          ],
        },
        readyPort: 10808,
        metricsPort: 11111,
        serverName: 'DE',
        splitTunnelMode: 'bypass',
        splitTunnelApps: ['com.bank.app', 'ru.local.app'],
      );
      expect(startArgs?['splitTunnelMode'], 'bypass');
      expect(startArgs?['splitTunnelApps'], ['com.bank.app', 'ru.local.app']);

      await core.syncWidgetState(
        status: 'connected',
        selectedId: 'srv-1',
        selectedName: 'DE',
        selectedCountry: 'DE',
        selectedStack: 'VLESS',
        selectedPingMs: 42,
        exitIp: '1.2.3.4',
        coreSummary: '',
        serversJson: '[]',
        configs: const {},
        splitTunnelMode: 'only',
        splitTunnelApps: const ['org.telegram.messenger'],
      );
      expect(synced?['splitTunnelMode'], 'only');
      expect(synced?['splitTunnelApps'], ['org.telegram.messenger']);
    });
  });

  group('Per-app split tunneling', () {
    test('SettingsStore persists splitTunnelMode and deduplicated splitTunnelApps', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsStore();
      await settings.load();
      expect(settings.splitTunnelMode, SplitTunnelMode.all);
      expect(settings.splitTunnelApps, isEmpty);

      settings.update((s) {
        s.splitTunnelMode = SplitTunnelMode.bypass;
        s.splitTunnelApps = ['org.telegram.messenger', 'com.bank.app'];
      });
      await Future<void>.delayed(Duration.zero);

      final reloaded = SettingsStore();
      await reloaded.load();
      expect(reloaded.splitTunnelMode, SplitTunnelMode.bypass);
      expect(reloaded.splitTunnelApps, ['com.bank.app', 'org.telegram.messenger']);
    });

    testWidgets('SettingsScreen opens SplitTunnelDialog on Android and saves rules', (
      tester,
    ) async {
      const channel = MethodChannel('rentgen/android_vpn');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'installedApps':
                return [
                  {
                    'packageName': 'org.telegram.messenger',
                    'label': 'Telegram',
                    'isSystem': false,
                    'hasLauncher': true,
                  },
                  {
                    'packageName': 'com.bank.mobile',
                    'label': 'MyBank',
                    'isSystem': false,
                    'hasLauncher': true,
                  },
                  {
                    'packageName': 'com.android.vending',
                    'label': 'Google Play Store',
                    'isSystem': true,
                    'hasLauncher': true,
                  },
                ];
              case 'status':
                return {'running': false, 'starting': false};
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
      final app = AppController(
        core: AndroidXrayCore(channel: channel),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(app.dispose);
      await tester.runAsync(app.init);
      expect(app.supportsSplitTunneling, isTrue);

      // Verify iOS and desktop cores do not advertise split tunneling.
      final iosApp = AppController(
        core: IosXrayCore(),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      addTearDown(iosApp.dispose);
      expect(iosApp.supportsSplitTunneling, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(body: SettingsScreen(app: app)),
        ),
      );
      await tester.pumpAndSettle();

      final rowFinder = find.byKey(const ValueKey('Per-app split tunneling'));
      expect(rowFinder, findsOneWidget);
      final configureBtn = find.descendant(
        of: rowFinder,
        matching: find.text('Configure…'),
      );
      await tester.ensureVisible(configureBtn);
      await tester.tap(configureBtn);
      await tester.pumpAndSettle();

      // User apps visible; system app hidden by default.
      expect(find.text('Telegram'), findsOneWidget);
      expect(find.text('MyBank'), findsOneWidget);
      expect(find.text('Google Play Store'), findsNothing);

      // Search filters by package name.
      await tester.enterText(find.byType(TextField).last, 'bank.mobile');
      await tester.pumpAndSettle();
      expect(find.text('MyBank'), findsOneWidget);
      expect(find.text('Telegram'), findsNothing);

      // Clear search, show system apps, select MyBank & Play Store.
      await tester.enterText(find.byType(TextField).last, '');
      await tester.pumpAndSettle();
      await tester.tap(find.text('System apps'));
      await tester.pumpAndSettle();
      expect(find.text('Google Play Store'), findsOneWidget);

      await tester.tap(find.text('MyBank'));
      await tester.pumpAndSettle();
      // Selecting an app while in 'All apps' auto-switches to 'Bypass selected'.
      expect(find.text('1 app bypassed (direct)'), findsOneWidget);

      await tester.tap(find.text('Only selected'));
      await tester.pumpAndSettle();
      expect(find.text('Only 1 app routed through VPN'), findsOneWidget);

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(app.settings.splitTunnelMode, SplitTunnelMode.only);
      expect(app.settings.splitTunnelApps, ['com.bank.mobile']);
      expect(find.text('Proxying only 1 app'), findsOneWidget);

      // Re-open, tap Clear and Save -> resets to All apps.
      await tester.tap(configureBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(app.settings.splitTunnelMode, SplitTunnelMode.all);
      expect(app.settings.splitTunnelApps, isEmpty);
    });
  });

  test('AppController watchdog probes candidates via Android pingBatch and settles on first working server', () async {
    const channel = MethodChannel('rentgen/android_vpn');
    final startedServers = <String>[];
    var activeServer = '';

    // Minimal local SOCKS5 server that succeeds only when activeServer == 'work-1'.
    final socksServer = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(socksServer.close);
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
        if (activeServer != 'work-1') {
          socket.destroy();
          return;
        }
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
        socket.add('HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n'.codeUnits);
        await socket.flush();
      } catch (_) {
      } finally {
        socket.destroy();
        await input.cancel();
      }
    });

    var vpnRunning = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'start':
              vpnRunning = true;
              activeServer = (call.arguments as Map)['serverName'] as String;
              startedServers.add(activeServer);
              return null;
            case 'stop':
              vpnRunning = false;
              return null;
            case 'status':
              return {'running': vpnRunning, 'starting': false};
            case 'logs':
              return '';
            case 'pingBatch':
              return jsonEncode({
                'success': true,
                'data': {
                  'results': [
                    {'success': true, 'delay': 35, 'error': ''},
                  ],
                },
              });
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
    app.settings.update((s) {
      s.socksPort = socksServer.port;
      s.watchdogEnabled = true;
      s.watchdogFailures = 1;
      s.watchdogCheckInternet = false;
      s.watchdogHotSwap = false;
      s.watchdogTimeoutSeconds = 1;
      s.watchdogProxyUrl = 'http://127.0.0.1:${socksServer.port}/204';
    });
    app.importText(
      'vless://00000000-0000-4000-8000-000000000001@127.0.0.1:443#dead-1\n'
      'vless://00000000-0000-4000-8000-000000000002@127.0.0.1:443#work-1\n'
      'vless://00000000-0000-4000-8000-000000000003@127.0.0.1:443#work-2',
    );
    await app.connect();
    expect(activeServer, 'dead-1');

    // Run watchdog cycle: dead-1 fails -> probes via Android pingBatch -> switches to work-1 and settles!
    await app.watchdog.runCycle();
    expect(activeServer, 'work-1');
    expect(app.watchdog.snapshot.switches, 1);
    expect(app.watchdog.snapshot.state, WatchdogState.ok);

    // Subsequent cycles stay on work-1 with no extra switches.
    for (var i = 0; i < 3; i++) {
      await app.watchdog.runCycle();
    }
    expect(activeServer, 'work-1');
    expect(startedServers, ['dead-1', 'work-1']);
    expect(app.watchdog.snapshot.switches, 1);
  });

  group('IosXrayCore', () {
    const iosChannel = MethodChannel('rentgen/ios_vpn');
    late List<MethodCall> calls;
    late bool running;

    setUp(() {
      calls = [];
      running = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(iosChannel, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'start':
                running = true;
                return null;
              case 'stop':
                running = false;
                return null;
              case 'status':
                return {'running': running, 'starting': false, 'mode': 'vpn'};
              case 'logs':
                return '';
              case 'xrayVersion':
                return '26.12.31';
              case 'pingBatch':
                return jsonEncode({
                  'success': true,
                  'data': {
                    'results': [
                      {'success': true, 'delay': 88, 'error': ''},
                    ],
                  },
                });
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(iosChannel, null);
    });

    test('uses rentgen/ios_vpn channel, utun0 inbound, and pingBatch', () async {
      final core = IosXrayCore();
      expect(core.platformLabel, 'iOS');
      expect(core.tunName, 'utun0');
      expect(await core.xrayVersion(), '26.12.31');

      await core.start(
        {
          'inbounds': [
            {'tag': 'socks', 'protocol': 'socks', 'port': 10808, 'listen': '127.0.0.1'},
          ],
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'freedom'},
          ],
        },
        readyPort: 10808,
        metricsPort: 11111,
        serverName: 'Tokyo',
      );
      expect(core.isRunning, isTrue);
      expect(await core.isActiveOnSystem(), isTrue);

      final startCall = calls.firstWhere((c) => c.method == 'start');
      final args = (startCall.arguments as Map).cast<String, dynamic>();
      final sent = jsonDecode(args['config'] as String) as Map<String, dynamic>;
      final inbounds = (sent['inbounds'] as List).cast<Map<String, dynamic>>();
      expect(inbounds.first['protocol'], 'tun');
      expect((inbounds.first['settings'] as Map)['name'], 'utun0');

      final pings = await core.pingBatch([
        Server(
          id: 'ios-1',
          name: 'Tokyo',
          kind: ServerKind.link,
          config: {'protocol': 'freedom'},
        ),
      ]);
      expect(pings, hasLength(1));
      expect(pings.first.ok, isTrue);
      expect(pings.first.delayMs, 88);

      await core.stop();
      expect(core.isRunning, isFalse);
    });
  });

  group('Material dynamic color', () {
    const warmMonet = {
      'accent1_200': 0xFFFFB787,
      'accent1_800': 0xFF4F2500,
      'accent1_700': 0xFF703800,
      'accent1_100': 0xFFFFDCC5,
      'accent2_700': 0xFF5A4131,
      'accent2_100': 0xFFFFDCC5,
      'neutral1_900': 0xFF201A17,
      'neutral1_800': 0xFF362F2B,
      'neutral1_100': 0xFFEDE0DA,
      'neutral2_200': 0xFFD7C2B9,
      'neutral2_300': 0xFFBBAA9F,
      'neutral2_400': 0xFF9F8D84,
      'neutral2_600': 0xFF6B5B53,
      'neutral2_700': 0xFF52443C,
      'neutral2_800': 0xFF3B2E27,
    };

    tearDown(() {
      AppColors.setDynamicPalette(null, enable: false);
    });

    test('defaults to original cyan and toggles cleanly when enabled', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsStore();
      await settings.load();
      expect(settings.dynamicColor, isFalse);

      AppColors.setDynamicPalette(warmMonet, enable: settings.dynamicColor);
      expect(AppColors.hasDynamicPalette, isTrue);
      expect(AppColors.isUsingDynamic, isFalse);
      expect(AppColors.primary, const Color(0xFF84D2E6));

      AppColors.applyDynamic(true);
      expect(AppColors.isUsingDynamic, isTrue);
      expect(AppColors.primary, const Color(0xFFFFB787));
      expect(AppColors.onPrimary, const Color(0xFF4F2500));
      expect(AppColors.primaryContainer, const Color(0xFF703800));
      expect(AppColors.background, isNot(AppPalette.defaultDark.background));

      AppColors.applyDynamic(false);
      expect(AppColors.isUsingDynamic, isFalse);
      expect(AppColors.primary, const Color(0xFF84D2E6));
      expect(AppColors.background, AppPalette.defaultDark.background);

      // Persistence check
      settings.update((s) => s.dynamicColor = true);
      await Future<void>.delayed(Duration.zero);
      final reloaded = SettingsStore();
      await reloaded.load();
      expect(reloaded.dynamicColor, isTrue);
    });

    testWidgets('Settings switch toggles Material dynamic color live', (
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

      // Simulate Android 12+ device with Monet palette available.
      AppColors.setDynamicPalette(warmMonet, enable: false);
      app.supportsDynamicColor = true;

      await tester.pumpWidget(
        ListenableBuilder(
          listenable: Listenable.merge([app.settings, app]),
          builder: (context, _) {
            AppColors.applyDynamic(app.settings.dynamicColor);
            return MaterialApp(
              theme: buildTheme(),
              home: Scaffold(body: SettingsScreen(app: app)),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final rowFinder = find.byKey(const ValueKey('Material dynamic color'));
      expect(rowFinder, findsOneWidget);
      expect(AppColors.isUsingDynamic, isFalse);
      expect(AppColors.primary, const Color(0xFF84D2E6));

      final toggle = find.descendant(
        of: rowFinder,
        matching: find.byType(AppSwitch),
      );
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(app.settings.dynamicColor, isTrue);
      expect(AppColors.isUsingDynamic, isTrue);
      expect(AppColors.primary, const Color(0xFFFFB787));

      // Toggle back off -> restores default cyan.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(app.settings.dynamicColor, isFalse);
      expect(AppColors.isUsingDynamic, isFalse);
      expect(AppColors.primary, const Color(0xFF84D2E6));
    });
  });

  testWidgets('mobile viewport uses bottom nav and renders all tabs without overflow', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    late Directory root;
    late AppController app;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('rentgen-mobile-');
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();
      await paths.coreDir.create(recursive: true);
      await File(paths.xrayBinary).writeAsString('not really xray');
      await Storage(paths.stateFile).flush(
        StoredState(
          selectedId: 'a',
          subscriptions: [
            Subscription(
              id: 's1',
              name: 'My sub',
              url: 'https://example.test/sub',
              updatedAt: DateTime.now(),
            ),
          ],
          servers: [
            Server(
              id: 'a',
              name: 'Amsterdam Fast Node',
              kind: ServerKind.link,
              config: {'protocol': 'freedom'},
              subscriptionId: 's1',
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

    tester.view.physicalSize = const Size(390, 844);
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

      // Mobile layout uses bottom navigation bar instead of desktop sidebar.
      expect(find.byKey(const Key('mobile-nav')), findsOneWidget);
      expect(find.byType(Sidebar), findsNothing);
      expect(find.byKey(const Key('mobile-status')), findsOneWidget);

      // Add a long log line and verify Logs screen wraps it cleanly on 390px.
      app.logs.log(
        LogLevel.warning,
        'latency',
        'Frankfurt-01: failed to dial remote upstream endpoint after handshake retry because the server closed the TCP stream unexpectedly',
      );

      // Navigate through all 4 tabs via bottom navigation without overflow.
      final nav = find.byKey(const Key('mobile-nav'));
      for (final label in ['Servers', 'Logs', 'Settings', 'Home']) {
        await tester.tap(find.descendant(of: nav, matching: find.text(label)));
        await tester.pumpAndSettle();
        if (label == 'Logs') {
          expect(
            find.textContaining('closed the TCP stream unexpectedly'),
            findsOneWidget,
          );
        }
      }

      // Connect and verify mobile status card reflects live state & exit IP.
      await tester.runAsync(app.connect);
      app.exitIp = '198.51.100.42';
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      final statusCard = find.byKey(const Key('mobile-status'));
      expect(
        find.descendant(of: statusCard, matching: find.text('Connected')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: statusCard,
          matching: find.text('Exit IP 198.51.100.42'),
        ),
        findsOneWidget,
      );
    } finally {
      await tester.runAsync(app.disconnect);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await app.shutdown();
        app.dispose();
        await root.delete(recursive: true);
      });
    }
  });

  testWidgets(
    'phone landscape and tablet portrait/landscape render without overflow or duplicate status',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Directory root;
      late AppController app;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('rentgen-multi-');
        AppPaths.overrideForTests(root);
        final paths = await AppPaths.get();
        await paths.coreDir.create(recursive: true);
        await File(paths.xrayBinary).writeAsString('not really xray');
        await Storage(paths.stateFile).flush(
          StoredState(
            selectedId: 'a',
            subscriptions: [
              Subscription(
                id: 's1',
                name: 'mememe',
                url: 'https://example.test/sub',
                updatedAt: DateTime.now(),
              ),
            ],
            servers: [
              Server(
                id: 'a',
                name: 'Amsterdam Fast Node',
                kind: ServerKind.link,
                config: {'protocol': 'freedom'},
                subscriptionId: 's1',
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

      addTearDown(tester.view.reset);

      try {
        // 1) Compact phone landscape (Galaxy S23: 780x360 dp)
        tester.view.physicalSize = const Size(780, 360);
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: AppShell(app: app),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('mobile-nav')), findsOneWidget);
        expect(find.byType(Sidebar), findsNothing);
        expect(find.byKey(const Key('mobile-status')), findsOneWidget);
        expect(find.text('Amsterdam Fast Node'), findsOneWidget);
        expect(find.text('Connect'), findsOneWidget);

        final nav = find.byKey(const Key('mobile-nav'));
        for (final label in ['Servers', 'Logs', 'Settings', 'Home']) {
          await tester.tap(find.descendant(of: nav, matching: find.text(label)));
          await tester.pumpAndSettle();
        }

        // 2) Tablet portrait (Galaxy Tab S9: 753x1205 dp): Sidebar shown, no duplicate mobile-status
        tester.view.physicalSize = const Size(753, 1205);
        await tester.pumpAndSettle();
        expect(find.byType(Sidebar), findsOneWidget);
        expect(find.byKey(const Key('mobile-nav')), findsNothing);
        expect(find.byKey(const Key('mobile-status')), findsNothing);

        final sidebar = find.byType(Sidebar);
        for (final label in ['Servers', 'Logs', 'Settings', 'Home']) {
          await tester.tap(
            find.descendant(of: sidebar, matching: find.text(label)),
          );
          await tester.pumpAndSettle();
        }

        // 3) Tablet landscape (Galaxy Tab S9: 1205x753 dp)
        tester.view.physicalSize = const Size(1205, 753);
        await tester.pumpAndSettle();
        expect(find.byType(Sidebar), findsOneWidget);
        expect(find.byKey(const Key('mobile-status')), findsNothing);
        for (final label in ['Servers', 'Logs', 'Settings', 'Home']) {
          await tester.tap(
            find.descendant(of: sidebar, matching: find.text(label)),
          );
          await tester.pumpAndSettle();
        }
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
