import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentgen/core/android_core.dart';
import 'package:rentgen/core/config_builder.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/proxy_core.dart';
import 'package:rentgen/l10n/app_strings.dart';
import 'package:rentgen/main.dart';
import 'package:rentgen/models/core_activity.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';

import 'support/fake_core.dart';

Map<String, dynamic> _vlessOutbound() => {
  'protocol': 'vless',
  'settings': {
    'address': '1.2.3.4',
    'port': 443,
    'id': '00000000-0000-4000-8000-000000000001',
    'encryption': 'none',
  },
  'streamSettings': {'network': 'tcp', 'security': 'reality'},
};

void main() {
  tearDown(() => L10n.setLanguage(AppLanguage.en));

  group('Xray-core TUN DNS & FakeDNS compliance', () {
    test('buildTunConfig wires dns-out and tun port-53 routing rule for FakeDNS/DNS', () {
      final settings = SettingsStore()..fakeDns = true;
      final server = Server(
        id: 's1',
        name: 'Test',
        kind: ServerKind.link,
        config: _vlessOutbound(),
      );
      final cfg = buildTunConfig(
        server,
        BuildOptions(settings: settings, metricsPort: 10811),
      );

      final outbounds = (cfg['outbounds'] as List).cast<Map<String, dynamic>>();
      final dnsOut = outbounds.firstWhere(
        (o) => o['protocol'] == 'dns',
        orElse: () => <String, dynamic>{},
      );
      expect(dnsOut['tag'], 'dns-out');
      expect((dnsOut['settings'] as Map)['nonIPQuery'], 'skip');

      final rules = ((cfg['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      expect(rules.first['inboundTag'], ['tun']);
      expect(rules.first['port'], 53);
      expect(rules.first['outboundTag'], 'dns-out');

      final tun = (cfg['inbounds'] as List).first as Map<String, dynamic>;
      expect((tun['sniffing'] as Map)['destOverride'], contains('fakedns'));

      final meta = CoreConfigMeta.fromConfig(cfg);
      expect(meta.nonProxyTags, contains('dns-out'));
    });

    test('buildTunConfig reuses existing dns outbound and avoids duplicate tun:53 rule', () {
      final settings = SettingsStore();
      final server = Server(
        id: 'j1',
        name: 'Custom JSON',
        kind: ServerKind.json,
        config: {
          'dns': {'servers': ['1.1.1.1']},
          'outbounds': [
            {..._vlessOutbound(), 'tag': 'proxy'},
            {'tag': 'custom-dns', 'protocol': 'dns'},
          ],
          'routing': {
            'rules': [
              {
                'type': 'field',
                'inboundTag': ['tun'],
                'port': 53,
                'outboundTag': 'custom-dns',
              },
            ],
          },
        },
      );
      final cfg = buildTunConfig(
        server,
        BuildOptions(settings: settings, metricsPort: 10811),
      );

      final outbounds = (cfg['outbounds'] as List).cast<Map<String, dynamic>>();
      expect(outbounds.where((o) => o['protocol'] == 'dns'), hasLength(1));
      final rules = ((cfg['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        rules.where((r) => r['port']?.toString() == '53'),
        hasLength(1),
      );
    });
  });

  group('Flutter MaterialApp localization compliance', () {
    testWidgets('RentgenApp wires locale and GlobalMaterialLocalizations delegates', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppController(
        core: FakeCore(),
        settings: SettingsStore(),
        logs: LogStore(persist: false),
        enableSystemIntegration: false,
      );
      await tester.runAsync(app.init);

      tester.view.physicalSize = const Size(1200, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      try {
        await tester.pumpWidget(RentgenApp(app: app));
        await tester.pumpAndSettle();

        BuildContext innerContext() =>
            tester.element(find.byType(Scaffold).first);

        expect(Localizations.localeOf(innerContext()), const Locale('en'));
        expect(MaterialLocalizations.of(innerContext()).cancelButtonLabel, 'Cancel');

        app.settings.update((s) => s.language = AppLanguage.ru);
        await tester.pumpAndSettle();
        expect(Localizations.localeOf(innerContext()), const Locale('ru'));
        expect(
          MaterialLocalizations.of(innerContext()).cancelButtonLabel.toLowerCase(),
          'отмена',
        );

        app.settings.update((s) => s.language = AppLanguage.zh);
        await tester.pumpAndSettle();
        expect(Localizations.localeOf(innerContext()), const Locale('zh'));
        expect(MaterialLocalizations.of(innerContext()).cancelButtonLabel, '取消');
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await app.shutdown();
          app.dispose();
        });
      }
    });
  });

  group('Resource disposal & Android VpnService compliance', () {
    test('XrayCore, AndroidXrayCore, and FakeCore close stream controllers on dispose', () async {
      final root = await Directory.systemTemp.createTemp('rentgen-disp-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      AppPaths.overrideForTests(root);
      final paths = await AppPaths.get();

      final xray = XrayCore(paths);
      final xrayDone = xray.logs.drain<void>();
      xray.dispose();
      xray.dispose(); // idempotent
      await xrayDone;

      final android = AndroidXrayCore();
      final androidDone = android.activity.drain<void>();
      android.dispose();
      android.dispose(); // idempotent
      await androidDone;

      final fake = FakeCore();
      final fakeDone = fake.crashes.drain<void>();
      fake.dispose();
      fake.dispose(); // idempotent
      await fakeDone;
    });

    test('Android VpnService tracks underlying networks and MainActivity shuts down executor', () {
      final vpnSrc = File(
        'android/app/src/main/kotlin/dev/rentgen/rentgen/RentgenVpnService.kt',
      ).readAsStringSync();
      expect(vpnSrc, contains('ConnectivityManager.NetworkCallback'));
      expect(vpnSrc, contains('registerDefaultNetworkCallback'));
      expect(vpnSrc, contains('setUnderlyingNetworks'));
      expect(vpnSrc, contains('NetworkCapabilities.TRANSPORT_VPN'));
      expect(vpnSrc, contains('unregisterNetworkCallback'));

      final mainSrc = File(
        'android/app/src/main/kotlin/dev/rentgen/rentgen/MainActivity.kt',
      ).readAsStringSync();
      expect(mainSrc, contains('override fun onDestroy()'));
      expect(mainSrc, contains('executor.shutdown()'));
    });
  });
}
