import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/core_installer.dart';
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
}
