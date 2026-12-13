import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/latency.dart';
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

  bool watchdogEnabled = false;
  int watchdogIntervalSeconds = 30;
  String watchdogProxyUrl = kDefaultProbeUrl;
  bool watchdogCheckInternet = true;
  String watchdogInternetUrl = kDefaultProbeUrl;
  int watchdogTimeoutSeconds = 6;
  int watchdogFailures = 2;
  bool watchdogAutoSwitch = true;
  bool watchdogRequireInternet = true;
  int watchdogCooldownSeconds = 60;
  int watchdogCandidates = 0;

  /// While connected, test the other servers in the background so that a
  /// dead config is swapped for one known to work without probing first.
  bool watchdogHotSwap = true;
  int watchdogHotSwapIntervalSeconds = 300;

  void _validateSettings() {
    pingConcurrency = pingConcurrency.clamp(1, 32);
    pingTimeoutSeconds = pingTimeoutSeconds.clamp(1, 60);
    pingAttempts = pingAttempts.clamp(1, 10);

    watchdogIntervalSeconds = watchdogIntervalSeconds.clamp(5, 3600);
    watchdogProxyUrl = isValidProbeUrl(watchdogProxyUrl)
        ? watchdogProxyUrl.trim()
        : kDefaultProbeUrl;
    watchdogInternetUrl = isValidProbeUrl(watchdogInternetUrl)
        ? watchdogInternetUrl.trim()
        : kDefaultProbeUrl;
    watchdogTimeoutSeconds = watchdogTimeoutSeconds.clamp(1, 60);
    watchdogFailures = watchdogFailures.clamp(1, 20);
    watchdogCooldownSeconds = watchdogCooldownSeconds.clamp(0, 3600);
    watchdogCandidates = watchdogCandidates.clamp(0, 1000);
    watchdogHotSwapIntervalSeconds = watchdogHotSwapIntervalSeconds.clamp(
      60,
      86400,
    );
    deviceId = isValidDeviceId(deviceId) ? deviceId.trim().toLowerCase() : '';
  }

  /// Device id sent as `X-Hwid` by the Happ header preset. Some providers
  /// tie a subscription to it; empty means one is made on first use.
  static final _deviceIdRe = RegExp(r'^[0-9a-fA-F]{1,64}$');
  static bool isValidDeviceId(String value) =>
      value.trim().isEmpty || _deviceIdRe.hasMatch(value.trim());

  String deviceId = '';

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
    watchdogEnabled = p.getBool('watchdogEnabled') ?? watchdogEnabled;
    watchdogIntervalSeconds =
        p.getInt('watchdogIntervalSeconds') ?? watchdogIntervalSeconds;
    watchdogProxyUrl = p.getString('watchdogProxyUrl') ?? watchdogProxyUrl;
    watchdogCheckInternet =
        p.getBool('watchdogCheckInternet') ?? watchdogCheckInternet;
    watchdogInternetUrl =
        p.getString('watchdogInternetUrl') ?? watchdogInternetUrl;
    watchdogTimeoutSeconds =
        p.getInt('watchdogTimeoutSeconds') ?? watchdogTimeoutSeconds;
    watchdogFailures = p.getInt('watchdogFailures') ?? watchdogFailures;
    watchdogAutoSwitch = p.getBool('watchdogAutoSwitch') ?? watchdogAutoSwitch;
    watchdogRequireInternet =
        p.getBool('watchdogRequireInternet') ?? watchdogRequireInternet;
    watchdogCooldownSeconds =
        p.getInt('watchdogCooldownSeconds') ?? watchdogCooldownSeconds;
    watchdogCandidates = p.getInt('watchdogCandidates') ?? watchdogCandidates;
    watchdogHotSwap = p.getBool('watchdogHotSwap') ?? watchdogHotSwap;
    watchdogHotSwapIntervalSeconds =
        p.getInt('watchdogHotSwapIntervalSeconds') ??
        watchdogHotSwapIntervalSeconds;
    _validateSettings();
    socksPort = p.getInt('socksPort') ?? socksPort;
    httpPort = p.getInt('httpPort') ?? httpPort;
    allowLan = p.getBool('allowLan') ?? allowLan;
    logLevel = pick(CoreLogLevel.values, 'logLevel', logLevel);
    launchAtLogin = p.getBool('launchAtLogin') ?? launchAtLogin;
    showInMenuBar = p.getBool('showInMenuBar') ?? showInMenuBar;
    deviceId = p.getString('deviceId') ?? deviceId;
    _validateSettings();
    notifyListeners();
  }

  /// Applies [change] and persists every field.
  void update(void Function(SettingsStore s) change) {
    change(this);
    _validateSettings();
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
      ..setBool('watchdogEnabled', watchdogEnabled)
      ..setInt('watchdogIntervalSeconds', watchdogIntervalSeconds)
      ..setString('watchdogProxyUrl', watchdogProxyUrl)
      ..setBool('watchdogCheckInternet', watchdogCheckInternet)
      ..setString('watchdogInternetUrl', watchdogInternetUrl)
      ..setInt('watchdogTimeoutSeconds', watchdogTimeoutSeconds)
      ..setInt('watchdogFailures', watchdogFailures)
      ..setBool('watchdogAutoSwitch', watchdogAutoSwitch)
      ..setBool('watchdogRequireInternet', watchdogRequireInternet)
      ..setInt('watchdogCooldownSeconds', watchdogCooldownSeconds)
      ..setInt('watchdogCandidates', watchdogCandidates)
      ..setBool('watchdogHotSwap', watchdogHotSwap)
      ..setInt('watchdogHotSwapIntervalSeconds', watchdogHotSwapIntervalSeconds)
      ..setInt('socksPort', socksPort)
      ..setInt('httpPort', httpPort)
      ..setBool('allowLan', allowLan)
      ..setString('logLevel', logLevel.name)
      ..setBool('launchAtLogin', launchAtLogin)
      ..setBool('showInMenuBar', showInMenuBar)
      ..setString('deviceId', deviceId);
  }
}
