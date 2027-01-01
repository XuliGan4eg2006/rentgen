import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/config_builder.dart';
import 'package:rentgen/core/core_installer.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/system_proxy.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/settings.dart';

void main() {
  test('SystemProxy Windows bypass list and PowerShell export format cleanly', () {
    expect(SystemProxy.windowsBypassList, contains('localhost'));
    expect(SystemProxy.windowsBypassList, contains('192.168.*'));
    expect(SystemProxy.windowsBypassList, endsWith('<local>'));

    final ps = SystemProxy.shellExportCommand(
      httpPort: 10809,
      socksPort: 10808,
      windows: true,
    );
    expect(ps, contains(r'$env:HTTP_PROXY="http://127.0.0.1:10809"'));
    expect(ps, contains(r'$env:HTTPS_PROXY="http://127.0.0.1:10809"'));
    expect(ps, contains(r'$env:ALL_PROXY="socks5h://127.0.0.1:10808"'));
  });

  test('buildTunConfig configures Wintun adapter, gateway, dns, and autoRoute on Windows', () {
    final settings = SettingsStore();
    final server = Server(
      id: 'w1',
      name: 'Test Link',
      kind: ServerKind.link,
      config: {
        'protocol': 'vless',
        'settings': {
          'address': '1.2.3.4',
          'port': 443,
          'id': '00000000-0000-0000-0000-000000000000',
        },
      },
    );

    final cfg = buildTunConfig(
      server,
      BuildOptions(settings: settings, metricsPort: 10812),
      windowsAutoRoute: true,
    );
    final tun = (cfg['inbounds'] as List).first as Map<String, dynamic>;
    final tunSettings = tun['settings'] as Map<String, dynamic>;
    expect(tun['tag'], 'tun');
    expect(tun['protocol'], 'tun');
    expect(tunSettings['name'], 'Rentgen');
    expect(tunSettings['desc'], 'Rentgen TUN');
    expect(tunSettings['mtu'], 1500);
    expect(tunSettings['gateway'], ['172.19.0.1/30']);
    expect(tunSettings['dns'], ['1.1.1.1', '8.8.8.8']);
    expect(tunSettings['autoSystemRoutingTable'], ['0.0.0.0/0']);
    expect(tunSettings['autoOutboundsInterface'], 'auto');
  });

  test('CoreInstaller.seedFromBundle also copies bundled wintun.dll when present', () async {
    final tmp = await Directory.systemTemp.createTemp('rentgen-win-seed-');
    addTearDown(() => tmp.delete(recursive: true));

    final appRoot = Directory('${tmp.path}/app')..createSync();
    final bundleDir = Directory('${tmp.path}/bundle')..createSync();
    final binName = Platform.isWindows ? 'xray.exe' : 'xray';

    await File('${bundleDir.path}/$binName').writeAsString('xray-bin');
    await File('${bundleDir.path}/wintun.dll').writeAsString('wintun-dll');
    await File('${bundleDir.path}/geoip.dat').writeAsString('geoip');
    await File('${bundleDir.path}/geosite.dat').writeAsString('geosite');
    await File('${bundleDir.path}/VERSION').writeAsString('26.12.31\n');

    AppPaths.overrideForTests(appRoot, bundledCoreDir: bundleDir);
    final paths = await AppPaths.get();
    final installer = CoreInstaller(paths);

    expect(await installer.seedFromBundle(), isTrue);
    expect(File('${paths.coreDir.path}/wintun.dll').existsSync(), isTrue);
    expect(File('${paths.coreDir.path}/wintun.dll').readAsStringSync(), 'wintun-dll');
  });
}
