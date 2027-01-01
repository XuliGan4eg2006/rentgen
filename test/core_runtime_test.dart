import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/android_core.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/proxy_core.dart';
import 'package:rentgen/models/core_activity.dart';
import 'package:rentgen/models/log_entry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  group('AndroidXrayCore telemetry, log parsing, and crash detection', () {
    const channel = MethodChannel('rentgen/android_vpn');
    late HttpServer metricsServer;
    late int tick;
    late Map<String, dynamic> statusPayload;
    late String pendingLogs;

    setUp(() async {
      tick = 0;
      statusPayload = {'running': true, 'starting': false};
      pendingLogs = '';
      metricsServer = await HttpServer.bind('127.0.0.1', 0);
      metricsServer.listen((req) async {
        tick++;
        final bytes = tick * 4096;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'memstats': {'Alloc': 12 * 1024 * 1024},
          'stats': {
            'inbound': {
              'tun': {'uplink': bytes, 'downlink': bytes * 3},
            },
            'outbound': {
              'proxy-1': {'uplink': bytes, 'downlink': bytes * 3},
              'direct': {'uplink': 128, 'downlink': 256},
            },
          },
          'observatory': {
            'status': [
              {'outbound_tag': 'proxy-1', 'alive': true, 'delay': 42, 'last_try_time': 1800000000},
              {'outbound_tag': 'proxy-2', 'alive': false, 'delay': 0, 'last_error_reason': 'timeout'},
            ],
          },
        }));
        await req.response.close();
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'start':
                statusPayload = {'running': true, 'starting': false};
                return null;
              case 'stop':
                statusPayload = {'running': false, 'starting': false};
                return null;
              case 'status':
                return statusPayload;
              case 'logs':
                final out = pendingLogs;
                pendingLogs = '';
                return out;
              default:
                return null;
            }
          });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await metricsServer.close(force: true);
    });

    test('parses access/dns/observatory logs, polls metrics, detects crash vs clean stop, and attaches', () async {
      final core = AndroidXrayCore(channel: channel);
      final logs = <LogEntry>[];
      final traffic = <TrafficSample>[];
      final activities = <CoreActivity>[];
      final crashes = <int>[];
      final subs = [
        core.logs.listen(logs.add),
        core.traffic.listen(traffic.add),
        core.activity.listen(activities.add),
        core.crashes.listen(crashes.add),
      ];
      addTearDown(() async {
        for (final s in subs) {
          await s.cancel();
        }
        await core.stop();
      });

      pendingLogs = [
        '2027/01/01 12:00:01 from 169.254.10.1:50000 accepted tcp:example.com:443 [tun -> proxy-1]',
        '2027/01/01 12:00:01 from 169.254.10.1:50001 accepted tcp:local.lan:80 [tun -> direct]',
        '2027/01/01 12:00:01 from 169.254.10.1:50002 accepted tcp:ads.example:443 [tun -> block]',
        '2027/01/01 12:00:01 from 169.254.10.1:50003 rejected proxy/socks: invalid version',
        '2027/01/01 12:00:01 UDP:1.1.1.1:53 got answer: example.com. -> [1.1.1.1] 15ms',
        '2027/01/01 12:00:01 [Info] app/observatory: checking proxy-2',
        '2027/01/01 12:00:01 [Warning] app/observatory: error ping url with proxy-2: i/o timeout',
        '2027/01/01 12:00:01 [Error] proxy/vless/outbound: handshake failed',
        'plain unformatted line',
      ].join('\n');

      await core.start(
        {
          'outbounds': [
            {'tag': 'proxy-1', 'protocol': 'vless', 'settings': {'address': '1.1.1.1', 'port': 443, 'id': 'u'}},
            {'tag': 'proxy-2', 'protocol': 'vless', 'settings': {'address': '2.2.2.2', 'port': 443, 'id': 'u'}},
            {'tag': 'direct', 'protocol': 'freedom'},
            {'tag': 'block', 'protocol': 'blackhole'},
          ],
          'routing': {
            'balancers': [
              {'tag': 'bal', 'selector': ['proxy-'], 'strategy': {'type': 'leastPing'}},
            ],
          },
          'observatory': {'subjectSelector': ['proxy-']},
        },
        readyPort: 10808,
        metricsPort: metricsServer.port,
      );

      // Wait for 2 poll ticks so delta traffic and activity snapshots arrive.
      await Future<void>.delayed(const Duration(milliseconds: 1300));

      expect(traffic, isNotEmpty);
      expect(traffic.last.downBps, greaterThan(0));
      expect(traffic.last.upBps, greaterThan(0));

      final latest = activities.last;
      expect(latest.running, isTrue);
      expect(latest.proxyConns, 1);
      expect(latest.directConns, 1);
      expect(latest.blockConns, 1);
      expect(latest.rejectedConns, 1);
      expect(latest.recentRoutes, hasLength(3));
      expect(latest.recentDns, isNotEmpty);
      expect(latest.recentErrors, isNotEmpty);
      expect(latest.memAllocBytes, 12 * 1024 * 1024);
      expect(latest.activeOutbound, 'proxy-1');
      expect(latest.observations['proxy-1']?.alive, isTrue);
      expect(latest.observations['proxy-1']?.delayMs, 42);
      expect(logs.any((l) => l.source == LogSource.access), isTrue);
      expect(logs.any((l) => l.source == LogSource.dns), isTrue);

      await expectLater(
        core.overrideBalancer('bal', 'proxy-1'),
        throwsA(isA<CoreStartException>()),
      );

      // Simulate unexpected native VPN crash -> emits crash code 1.
      statusPayload = {'running': false, 'starting': false, 'error': 'tun fd closed'};
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      expect(crashes, [1]);
      expect(core.isRunning, isFalse);

      // attachRunning + clean user disconnect (no error) -> emits exit code 0.
      statusPayload = {'running': true, 'starting': false};
      core.attachRunning(metricsPort: metricsServer.port);
      expect(core.isRunning, isTrue);
      expect(core.metricsPort, metricsServer.port);
      statusPayload = {'running': false, 'starting': false};
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      expect(crashes, [1, 0]);
      expect(core.isRunning, isFalse);
    });
  });

  group('XrayCore startup guards, buildCoreActivity, and process lifecycle', () {
    late Directory root;
    late AppPaths paths;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('rentgen-core-');
      AppPaths.overrideForTests(root);
      paths = await AppPaths.get();
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    test('start fails cleanly when binary is missing or readyPort is already bound', () async {
      final core = XrayCore(paths);
      await expectLater(
        core.start({}, readyPort: 10808, metricsPort: 10811),
        throwsA(isA<CoreStartException>().having((e) => e.message, 'message', contains('not installed'))),
      );

      await paths.coreDir.create(recursive: true);
      await File(paths.xrayBinary).writeAsString('stub');

      final occupied = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(occupied.close);
      await expectLater(
        core.start({}, readyPort: occupied.port, metricsPort: occupied.port + 1),
        throwsA(isA<CoreStartException>().having((e) => e.message, 'message', contains('already in use'))),
      );
    });

    test('buildCoreActivity resolves override, chosenTargets, random best observation, fallback, and traffic priority', () {
      final now = DateTime(2027, 1, 1, 12, 0, 0);
      expect(
        XrayCore.buildCoreActivity(
          running: false,
          meta: const CoreConfigMeta(),
          balancers: const [],
          observations: const {},
          outboundTraffic: const {},
          now: now,
        ).running,
        isFalse,
      );

      final meta = CoreConfigMeta.fromConfig({
        'outbounds': [
          {'tag': 'proxy-a', 'protocol': 'vless', 'settings': {}},
          {'tag': 'proxy-b', 'protocol': 'vless', 'settings': {}},
          {'tag': 'fb', 'protocol': 'vless', 'settings': {}},
          {'tag': 'direct', 'protocol': 'freedom'},
        ],
        'routing': {
          'balancers': [
            {
              'tag': 'bal',
              'selector': ['proxy-'],
              'fallbackTag': 'fb',
              'strategy': {'type': 'random'},
            },
          ],
        },
        'observatory': {'subjectSelector': ['proxy-']},
      });

      // 1. Random strategy with no chosenTargets picks fastest alive observation
      final obs = {
        'proxy-a': const OutboundObservation(tag: 'proxy-a', alive: true, delayMs: 90),
        'proxy-b': const OutboundObservation(tag: 'proxy-b', alive: true, delayMs: 35),
      };
      final pickedFastest = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: obs,
        outboundTraffic: const {},
        now: now,
      );
      expect(pickedFastest.activeOutbound, 'proxy-b');
      expect(pickedFastest.activeDelayMs, 35);

      // 2. Fallback tag used when no observations are alive
      final fb = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: const {
          'proxy-a': OutboundObservation(tag: 'proxy-a', alive: false),
        },
        outboundTraffic: const {},
        now: now,
      );
      expect(fb.activeOutbound, 'fb');
      expect(fb.usingFallback, isTrue);

      // 3. Pinned override takes priority over chosenTargets
      final pinned = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: [meta.balancers.first.copyWith(overrideTarget: 'proxy-a')],
        observations: obs,
        outboundTraffic: const {},
        now: now,
      );
      expect(pinned.activeOutbound, 'proxy-a');

      // 4. Fresh live traffic overrides balancer pick; stale (>45s) yields back to balancer
      final fromTraffic = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: obs,
        outboundTraffic: const {},
        lastProxyOutbound: 'proxy-a',
        lastProxyOutboundAt: now.subtract(const Duration(seconds: 5)),
        now: now,
      );
      expect(fromTraffic.activeOutbound, 'proxy-a');

      final staleTraffic = XrayCore.buildCoreActivity(
        running: true,
        meta: meta,
        balancers: meta.balancers,
        observations: obs,
        outboundTraffic: const {},
        lastProxyOutbound: 'proxy-a',
        lastProxyOutboundAt: now.subtract(const Duration(seconds: 90)),
        now: now,
      );
      expect(staleTraffic.activeOutbound, 'proxy-b');
    });

    test(
      'XrayCore runs process, polls /debug/vars & logs, pins balancer, and detects unexpected exit',
      () async {
        // Reserve 3 free local ports for socks, metrics, api.
        Future<int> freePort() async {
          final s = await ServerSocket.bind('127.0.0.1', 0);
          final p = s.port;
          await s.close();
          return p;
        }

        final socksPort = await freePort();
        final metricsPort = await freePort();
        final apiPort = await freePort();

        await paths.coreDir.create(recursive: true);
        final fakeBin = File(paths.xrayBinary);
        await fakeBin.writeAsString('''#!/usr/bin/env python3
import http.server, json, signal, socket, sys, threading, time

if len(sys.argv) >= 3 and sys.argv[1] == "api":
    if sys.argv[2] == "bi":
        print(json.dumps({"balancer": {"principle_target": {"tag": ["proxy-1"]}, "override": {"target": ""}}}))
    sys.exit(0)

cfg_path = sys.argv[sys.argv.index("-c") + 1]
cfg = json.load(open(cfg_path))
socks_port = cfg["inbounds"][0]["port"]
metrics_port = int(cfg["metrics"]["listen"].split(":")[-1])

tick = [0]
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        tick[0] += 1
        b = tick[0] * 2048
        body = json.dumps({
            "memstats": {"Alloc": 8388608},
            "stats": {
                "inbound": {"socks": {"uplink": b, "downlink": b * 2}},
                "outbound": {"proxy-1": {"uplink": b, "downlink": b * 2}},
            },
            "observatory": {"status": [{"outbound_tag": "proxy-1", "alive": True, "delay": 27}]},
        }).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args): pass

socks = socket.socket()
socks.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
socks.bind(("127.0.0.1", socks_port))
socks.listen(5)

srv = http.server.ThreadingHTTPServer(("127.0.0.1", metrics_port), Handler)
threading.Thread(target=srv.serve_forever, daemon=True).start()

print("2027/01/01 12:00:00 from 127.0.0.1:51000 accepted tcp:example.com:443 [socks -> proxy-1]", flush=True)
print("2027/01/01 12:00:00 UDP:1.1.1.1:53 got answer: example.com. -> [93.184.216.34] 12ms", flush=True)
print("2027/01/01 12:00:00 [Info] app/observatory: checking proxy-1", flush=True)

signal.signal(signal.SIGUSR1, lambda *_: sys.exit(42))
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
while True:
    time.sleep(0.1)
''');
        await Process.run('chmod', ['755', fakeBin.path]);

        final core = XrayCore(paths);
        final traffic = <TrafficSample>[];
        final activities = <CoreActivity>[];
        final crashes = <int>[];
        final subs = [
          core.traffic.listen(traffic.add),
          core.activity.listen(activities.add),
          core.crashes.listen(crashes.add),
        ];
        addTearDown(() async {
          for (final s in subs) {
            await s.cancel();
          }
          await core.stop();
        });

        await core.start(
          {
            'inbounds': [
              {'tag': 'socks', 'protocol': 'socks', 'listen': '127.0.0.1', 'port': socksPort},
            ],
            'outbounds': [
              {'tag': 'proxy-1', 'protocol': 'vless', 'settings': {'address': '1.1.1.1', 'port': 443, 'id': 'u'}},
            ],
            'metrics': {'tag': 'metrics', 'listen': '127.0.0.1:$metricsPort'},
            'routing': {
              'balancers': [
                {'tag': 'bal', 'selector': ['proxy-'], 'strategy': {'type': 'leastPing'}},
              ],
            },
            'observatory': {'subjectSelector': ['proxy-']},
          },
          readyPort: socksPort,
          metricsPort: metricsPort,
          apiPort: apiPort,
        );

        expect(core.isRunning, isTrue);
        expect(core.pid, isNotNull);
        expect(File(paths.pidFile).existsSync(), isTrue);

        await Future<void>.delayed(const Duration(milliseconds: 1300));
        expect(traffic, isNotEmpty);
        expect(traffic.last.downBps, greaterThan(0));
        expect(activities.last.activeOutbound, 'proxy-1');
        expect(activities.last.proxyConns, greaterThanOrEqualTo(1));
        expect(activities.last.recentDns, isNotEmpty);

        // Pin & unpin balancer via API
        await core.overrideBalancer('bal', 'proxy-1');
        await core.overrideBalancer('bal', null);

        // Simulate unexpected crash via SIGUSR1 -> exit code 42
        Process.killPid(core.pid!, ProcessSignal.sigusr1);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(crashes, [42]);
        expect(core.isRunning, isFalse);
      },
      skip: Platform.isWindows ? 'POSIX fake xray script test' : false,
    );
  });
}
