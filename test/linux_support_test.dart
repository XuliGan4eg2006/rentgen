import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/config_builder.dart';
import 'package:rentgen/core/core_installer.dart';
import 'package:rentgen/core/linux_tun_caps.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/system_proxy.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/settings.dart';

void main() {
  test('gnomeIgnoreHostsLiteral formats GVariant string array cleanly', () {
    expect(
      SystemProxy.gnomeIgnoreHostsLiteral(['localhost', '127.0.0.1', '::1']),
      "['localhost', '127.0.0.1', '::1']",
    );
    final defaults = SystemProxy.gnomeIgnoreHostsLiteral();
    expect(defaults, startsWith("["));
    expect(defaults, endsWith("]"));
    expect(defaults, contains("'localhost'"));
    expect(defaults, contains("'192.168.0.0/16'"));
  });

  test('shellExportCommand includes http, https, and socks5h exports', () {
    final cmd = SystemProxy.shellExportCommand(
      httpPort: 10809,
      socksPort: 10808,
      windows: false,
    );
    expect(cmd, contains('http_proxy=http://127.0.0.1:10809'));
    expect(cmd, contains('https_proxy=http://127.0.0.1:10809'));
    expect(cmd, contains('all_proxy=socks5h://127.0.0.1:10808'));
  });

  test('CoreInstaller.seedFromBundle copies bundled xray & geo and upgrades on version bump', () async {
    final tmp = await Directory.systemTemp.createTemp('rentgen-bundle-seed-');
    addTearDown(() => tmp.delete(recursive: true));

    final appRoot = Directory('${tmp.path}/app')..createSync();
    final bundleDir = Directory('${tmp.path}/bundle')..createSync();
    final binName = Platform.isWindows ? 'xray.exe' : 'xray';

    await File('${bundleDir.path}/$binName').writeAsString('#!/bin/sh\necho v1\n');
    await File('${bundleDir.path}/geoip.dat').writeAsString('geoip-v1');
    await File('${bundleDir.path}/geosite.dat').writeAsString('geosite-v1');
    await File('${bundleDir.path}/VERSION').writeAsString('26.12.31\n');

    AppPaths.overrideForTests(appRoot, bundledCoreDir: bundleDir);
    final paths = await AppPaths.get();
    final installer = CoreInstaller(paths);

    expect(installer.isInstalled, isFalse);
    expect(await installer.seedFromBundle(), isTrue);
    expect(installer.isInstalled, isTrue);
    expect(installer.hasGeoip, isTrue);
    expect(installer.hasGeosite, isTrue);
    expect(File(paths.xrayBinary).readAsStringSync(), contains('v1'));

    // Second run with same VERSION is a no-op.
    expect(await installer.seedFromBundle(), isFalse);

    // Simulating an app upgrade with a newer bundled Xray-core replaces the binary.
    await File('${bundleDir.path}/$binName').writeAsString('#!/bin/sh\necho v2\n');
    await File('${bundleDir.path}/VERSION').writeAsString('27.1.1\n');
    expect(await installer.seedFromBundle(), isTrue);
    expect(File(paths.xrayBinary).readAsStringSync(), contains('v2'));
  });

  group('buildTunConfig Linux auto-routing', () {
    test('configures gateway, split-default routes, and autoOutboundsInterface on Linux', () {
      final settings = SettingsStore();
      final server = Server(
        id: 's1',
        name: 'Test JSON',
        kind: ServerKind.json,
        config: {
          'inbounds': [
            {'tag': 'socks-in', 'protocol': 'socks', 'port': 10808},
            {'tag': 'http-in', 'protocol': 'http', 'port': 10809},
          ],
          'outbounds': [
            {'tag': 'proxy-1', 'protocol': 'vless', 'settings': {}},
            {'tag': 'direct', 'protocol': 'freedom'},
          ],
          'routing': {
            'rules': [
              {
                'type': 'field',
                'inboundTag': ['lo-in-1'],
                'outboundTag': 'direct',
              },
              {
                'type': 'field',
                'inboundTag': ['socks-in', 'http-in'],
                'outboundTag': 'proxy-1',
              },
            ],
          },
        },
      );

      final cfg = buildTunConfig(
        server,
        BuildOptions(settings: settings, metricsPort: 10812),
        linuxAutoRoute: true,
        includeIpv6: false,
      );
      final tun = (cfg['inbounds'] as List).first as Map<String, dynamic>;
      final tunSettings = tun['settings'] as Map<String, dynamic>;
      expect(tun['tag'], 'tun');
      expect(tun['protocol'], 'tun');
      expect(tunSettings['name'], 'rentgen0');
      expect(tunSettings['mtu'], 1500);
      expect(tunSettings['gateway'], ['172.19.0.1/30']);
      expect(tunSettings['autoSystemRoutingTable'], ['0.0.0.0/1', '128.0.0.0/1']);
      expect(tunSettings['autoOutboundsInterface'], 'auto');

      // JSON rules targeting socks/http inbounds should also include `tun`,
      // while internal loopback rules stay untouched.
      final rules = ((cfg['routing'] as Map)['rules'] as List).cast<Map>();
      expect(rules[0]['inboundTag'], ['lo-in-1']);
      expect(rules[1]['inboundTag'], ['socks-in', 'http-in', 'tun']);

      // Dual-stack IPv6 adds IPv6 gateway and split-default routes.
      final cfg6 = buildTunConfig(
        server,
        BuildOptions(settings: settings, metricsPort: 10812),
        linuxAutoRoute: true,
        includeIpv6: true,
      );
      final tun6 = ((cfg6['inbounds'] as List).first as Map)['settings'] as Map;
      expect(tun6['gateway'], ['172.19.0.1/30', 'fdfe:dcba:9876::1/126']);
      expect(
        tun6['autoSystemRoutingTable'],
        ['0.0.0.0/1', '128.0.0.0/1', '::/1', '8000::/1'],
      );
    });
  });

  group('LinuxTunCaps', () {
    test('parseGetcapOutput handles legacy and modern libcap formats', () {
      expect(
        LinuxTunCaps.parseGetcapOutput(
          '/home/u/.local/share/rentgen/core/xray = cap_net_bind_service,cap_net_admin,cap_net_raw+ep\n',
        ),
        isTrue,
      );
      expect(
        LinuxTunCaps.parseGetcapOutput(
          '/home/u/.local/share/rentgen/core/xray cap_net_bind_service,cap_net_admin,cap_net_raw=ep\n',
        ),
        isTrue,
      );
      expect(
        LinuxTunCaps.parseGetcapOutput(
          '/home/u/.local/share/rentgen/core/xray cap_net_admin,cap_net_raw=eip cap_net_bind_service=ep\n',
        ),
        isTrue,
      );
      // Missing cap_net_raw (needed for SO_BINDTODEVICE on older kernels)
      expect(
        LinuxTunCaps.parseGetcapOutput(
          '/home/u/.local/share/rentgen/core/xray cap_net_admin,cap_net_bind_service=ep\n',
        ),
        isFalse,
      );
      // Missing cap_net_admin
      expect(
        LinuxTunCaps.parseGetcapOutput(
          '/home/u/.local/share/rentgen/core/xray cap_net_bind_service,cap_net_raw=ep\n',
        ),
        isFalse,
      );
      // Missing effective bit (`+p` only)
      expect(
        LinuxTunCaps.parseGetcapOutput(
          '/home/u/.local/share/rentgen/core/xray cap_net_admin,cap_net_raw,cap_net_bind_service=p\n',
        ),
        isFalse,
      );
      expect(LinuxTunCaps.parseGetcapOutput(''), isFalse);
    });

    test('isRpFilterCompatible detects strict rp_filter=1 and accepts loose=2/0', () async {
      final tmp = await Directory.systemTemp.createTemp('rentgen-rpfilter-');
      addTearDown(() => tmp.delete(recursive: true));

      void writeRp(String iface, String val) {
        final d = Directory('${tmp.path}/$iface')..createSync(recursive: true);
        File('${d.path}/rp_filter').writeAsStringSync('$val\n');
      }

      writeRp('lo', '1');
      writeRp('default', '1');
      writeRp('all', '2');
      writeRp('eth0', '2');
      expect(LinuxTunCaps.isRpFilterCompatible(procConfDir: tmp), isTrue);

      writeRp('all', '1');
      expect(LinuxTunCaps.isRpFilterCompatible(procConfDir: tmp), isFalse);

      writeRp('all', '0');
      writeRp('eth0', '1');
      expect(LinuxTunCaps.isRpFilterCompatible(procConfDir: tmp), isFalse);

      writeRp('eth0', '2');
      expect(LinuxTunCaps.isRpFilterCompatible(procConfDir: tmp), isTrue);
    });

    test('hasIpv6DefaultRoute parses /proc/net/ipv6_route and respects disable_ipv6', () async {
      final tmp = await Directory.systemTemp.createTemp('rentgen-ipv6-');
      addTearDown(() => tmp.delete(recursive: true));

      final disableFile = File('${tmp.path}/disable_ipv6')..writeAsStringSync('0\n');
      final routeFile = File('${tmp.path}/ipv6_route')
        ..writeAsStringSync(
          'fe800000000000000000000000000000 40 00000000000000000000000000000000 00 00000000000000000000000000000000 00000100 00000001 00000000 00000001 eth0\n',
        );
      expect(
        LinuxTunCaps.hasIpv6DefaultRoute(
          ipv6RouteFile: routeFile,
          disableIpv6File: disableFile,
        ),
        isFalse,
      );

      routeFile.writeAsStringSync(
        '00000000000000000000000000000000 00 00000000000000000000000000000000 00 fe800000000000000000000000000001 00000064 00000001 00000000 00000003 eth0\n',
      );
      expect(
        LinuxTunCaps.hasIpv6DefaultRoute(
          ipv6RouteFile: routeFile,
          disableIpv6File: disableFile,
        ),
        isTrue,
      );

      disableFile.writeAsStringSync('1\n');
      expect(
        LinuxTunCaps.hasIpv6DefaultRoute(
          ipv6RouteFile: routeFile,
          disableIpv6File: disableFile,
        ),
        isFalse,
      );
    });

    test('grantCapabilities runs pkexec setup script and verifies getcap + rp_filter', () async {
      final tmp = await Directory.systemTemp.createTemp('rentgen-caps-');
      addTearDown(() => tmp.delete(recursive: true));
      final xray = File('${tmp.path}/xray')..writeAsStringSync('bin');
      final procConf = Directory('${tmp.path}/conf')..createSync();
      final allDir = Directory('${procConf.path}/all')..createSync();
      final rpFile = File('${allDir.path}/rp_filter')..writeAsStringSync('1\n');

      var granted = false;
      final invoked = <(String, List<String>)>[];
      Future<ProcessResult> fakeRun(String exe, List<String> args) async {
        invoked.add((exe, args));
        if (exe == '/usr/bin/pkexec') {
          granted = true;
          rpFile.writeAsStringSync('2\n');
          return ProcessResult(0, 0, '', '');
        }
        if (exe == '/usr/sbin/getcap') {
          return ProcessResult(
            0,
            0,
            granted
                ? '${xray.path} cap_net_admin,cap_net_bind_service,cap_net_raw=ep\n'
                : '',
            '',
          );
        }
        return ProcessResult(0, 1, '', 'unexpected');
      }

      expect(
        await LinuxTunCaps.isTunReady(
          xray.path,
          run: fakeRun,
          getcapPath: '/usr/sbin/getcap',
          procConfDir: procConf,
        ),
        isFalse,
      );

      invoked.clear();
      final res = await LinuxTunCaps.grantCapabilities(
        xray.path,
        run: fakeRun,
        pkexecPath: '/usr/bin/pkexec',
        setcapPath: '/usr/sbin/setcap',
        getcapPath: '/usr/sbin/getcap',
        procConfDir: procConf,
      );
      expect(res.ok, isTrue);
      expect(invoked.first.$1, '/usr/bin/pkexec');
      expect(invoked.first.$2[0], '/bin/sh');
      expect(invoked.first.$2[1], '-c');
      expect(invoked.first.$2[3], 'rentgen-tun-setup');
      expect(invoked.first.$2[4], '/usr/sbin/setcap');
      expect(invoked.first.$2[5], LinuxTunCaps.requiredCapSpec);
      expect(invoked.first.$2[6], xray.path);
      expect(
        await LinuxTunCaps.isTunReady(
          xray.path,
          run: fakeRun,
          getcapPath: '/usr/sbin/getcap',
          procConfDir: procConf,
        ),
        isTrue,
      );

      // Cancelled password prompt (pkexec exit 126)
      final cancelled = await LinuxTunCaps.grantCapabilities(
        xray.path,
        run: (exe, args) async => ProcessResult(0, 126, '', 'dismissed'),
        pkexecPath: '/usr/bin/pkexec',
        setcapPath: '/usr/sbin/setcap',
        getcapPath: '/usr/sbin/getcap',
        procConfDir: procConf,
      );
      expect(cancelled.outcome, LinuxCapsOutcome.cancelled);
    });
  });
}
