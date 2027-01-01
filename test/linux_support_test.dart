import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/core_installer.dart';
import 'package:rentgen/core/linux_tun_caps.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/system_proxy.dart';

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
    final cmd = SystemProxy.shellExportCommand(httpPort: 10809, socksPort: 10808);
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
          '/home/u/.local/share/rentgen/core/xray cap_net_admin=eip cap_net_bind_service=ep\n',
        ),
        isTrue,
      );
      // Missing cap_net_admin
      expect(
        LinuxTunCaps.parseGetcapOutput(
          '/home/u/.local/share/rentgen/core/xray cap_net_bind_service=ep\n',
        ),
        isFalse,
      );
      // Missing effective bit (`+p` only)
      expect(
        LinuxTunCaps.parseGetcapOutput(
          '/home/u/.local/share/rentgen/core/xray cap_net_admin,cap_net_bind_service=p\n',
        ),
        isFalse,
      );
      expect(LinuxTunCaps.parseGetcapOutput(''), isFalse);
    });

    test('grantCapabilities runs pkexec setcap and verifies via getcap', () async {
      final tmp = await Directory.systemTemp.createTemp('rentgen-caps-');
      addTearDown(() => tmp.delete(recursive: true));
      final xray = File('${tmp.path}/xray')..writeAsStringSync('bin');

      var granted = false;
      final invoked = <(String, List<String>)>[];
      Future<ProcessResult> fakeRun(String exe, List<String> args) async {
        invoked.add((exe, args));
        if (exe == '/usr/bin/pkexec') {
          granted = true;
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
        await LinuxTunCaps.hasCapabilities(
          xray.path,
          run: fakeRun,
          getcapPath: '/usr/sbin/getcap',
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
      );
      expect(res.ok, isTrue);
      expect(invoked.first.$1, '/usr/bin/pkexec');
      expect(invoked.first.$2, [
        '/usr/sbin/setcap',
        LinuxTunCaps.requiredCapSpec,
        xray.path,
      ]);
      expect(
        await LinuxTunCaps.hasCapabilities(
          xray.path,
          run: fakeRun,
          getcapPath: '/usr/sbin/getcap',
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
      );
      expect(cancelled.outcome, LinuxCapsOutcome.cancelled);
    });
  });
}
