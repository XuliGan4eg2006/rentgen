import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/log_entry.dart';

enum ConnectionMode {
  systemProxy('System proxy'),
  tun('TUN (full VPN)');

  const ConnectionMode(this.label);
  final String label;
}

enum RoutingPreset {
  bypassLanAndCountry('Bypass LAN & local country'),
  bypassLan('Bypass LAN'),
  global('Proxy everything'),
  rulesOnly('Custom rules only');

  const RoutingPreset(this.label);
  final String label;
}

enum DomainStrategy {
  asIs('AsIs'),
  ipIfNonMatch('IPIfNonMatch'),
  ipOnDemand('IPOnDemand');

  const DomainStrategy(this.label);
  final String label;
}

enum CoreLogLevel {
  debug('Debug', LogLevel.debug),
  info('Info', LogLevel.info),
  warning('Warning', LogLevel.warning),
  error('Error', LogLevel.error),
  none('None', null);

  const CoreLogLevel(this.label, this.level);
  final String label;
  final LogLevel? level;
}

/// User preferences, persisted with shared_preferences.
class SettingsStore extends ChangeNotifier {
  SharedPreferences? _prefs;

  ConnectionMode mode = ConnectionMode.systemProxy;
  bool connectOnLaunch = false;
  bool reconnectAutomatically = true;

  RoutingPreset routingPreset = RoutingPreset.bypassLanAndCountry;
  DomainStrategy domainStrategy = DomainStrategy.ipIfNonMatch;
  bool blockAds = true;
  int customRuleCount = 0;

  String remoteDns = 'https://1.1.1.1/dns-query';
  String directDns = 'localhost';
  bool fakeDns = false;

  int pingConcurrency = 4;
  int pingTimeoutSeconds = 8;
  int pingAttempts = 2;

  void _validatePingSettings() {
    pingConcurrency = pingConcurrency.clamp(1, 32);
    pingTimeoutSeconds = pingTimeoutSeconds.clamp(1, 60);
    pingAttempts = pingAttempts.clamp(1, 10);
  }

  int socksPort = 10808;
  int httpPort = 10809;
  bool allowLan = false;

  CoreLogLevel logLevel = CoreLogLevel.info;

  bool launchAtLogin = false;
  bool showInMenuBar = true;
  String language = 'English';

  Future<void> load() async {
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (_) {
      return; // Tests / unsupported platforms: keep defaults.
    }
    final p = _prefs!;
    T pick<T extends Enum>(List<T> values, String key, T fallback) {
      final name = p.getString(key);
      return values.firstWhere((v) => v.name == name, orElse: () => fallback);
    }

    mode = pick(ConnectionMode.values, 'mode', mode);
    connectOnLaunch = p.getBool('connectOnLaunch') ?? connectOnLaunch;
    reconnectAutomatically =
        p.getBool('reconnectAutomatically') ?? reconnectAutomatically;
    routingPreset = pick(RoutingPreset.values, 'routingPreset', routingPreset);
    domainStrategy = pick(
      DomainStrategy.values,
      'domainStrategy',
      domainStrategy,
    );
    blockAds = p.getBool('blockAds') ?? blockAds;
    remoteDns = p.getString('remoteDns') ?? remoteDns;
    directDns = p.getString('directDns') ?? directDns;
    fakeDns = p.getBool('fakeDns') ?? fakeDns;
    pingConcurrency = p.getInt('pingConcurrency') ?? pingConcurrency;
    pingTimeoutSeconds = p.getInt('pingTimeoutSeconds') ?? pingTimeoutSeconds;
    pingAttempts = p.getInt('pingAttempts') ?? pingAttempts;
    _validatePingSettings();
    socksPort = p.getInt('socksPort') ?? socksPort;
    httpPort = p.getInt('httpPort') ?? httpPort;
    allowLan = p.getBool('allowLan') ?? allowLan;
    logLevel = pick(CoreLogLevel.values, 'logLevel', logLevel);
    launchAtLogin = p.getBool('launchAtLogin') ?? launchAtLogin;
    showInMenuBar = p.getBool('showInMenuBar') ?? showInMenuBar;
    notifyListeners();
  }

  /// Applies [change] and persists every field.
  void update(void Function(SettingsStore s) change) {
    change(this);
    _validatePingSettings();
    notifyListeners();
    final p = _prefs;
    if (p == null) return;
    p
      ..setString('mode', mode.name)
      ..setBool('connectOnLaunch', connectOnLaunch)
      ..setBool('reconnectAutomatically', reconnectAutomatically)
      ..setString('routingPreset', routingPreset.name)
      ..setString('domainStrategy', domainStrategy.name)
      ..setBool('blockAds', blockAds)
      ..setString('remoteDns', remoteDns)
      ..setString('directDns', directDns)
      ..setBool('fakeDns', fakeDns)
      ..setInt('pingConcurrency', pingConcurrency)
      ..setInt('pingTimeoutSeconds', pingTimeoutSeconds)
      ..setInt('pingAttempts', pingAttempts)
      ..setInt('socksPort', socksPort)
      ..setInt('httpPort', httpPort)
      ..setBool('allowLan', allowLan)
      ..setString('logLevel', logLevel.name)
      ..setBool('launchAtLogin', launchAtLogin)
      ..setBool('showInMenuBar', showInMenuBar);
  }
}
