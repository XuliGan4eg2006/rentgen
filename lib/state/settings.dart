import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/latency.dart';
import '../models/log_entry.dart';
import '../models/server_sort.dart';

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

enum RuleAction {
  proxy('Proxy'),
  direct('Direct'),
  block('Block');

  const RuleAction(this.label);
  final String label;
}

enum RuleMatchType {
  domain('Domain'),
  ip('IP / CIDR');

  const RuleMatchType(this.label);
  final String label;
}

/// Android per-app VPN split tunneling mode.
enum SplitTunnelMode {
  all('All apps'),
  bypass('Bypass selected'),
  only('Only selected');

  const SplitTunnelMode(this.label);
  final String label;
}

/// User-defined routing rule applied ahead of default / catch-all rules.
class CustomRule {
  const CustomRule({
    required this.id,
    required this.action,
    required this.matchType,
    required this.pattern,
    this.enabled = true,
  });

  final String id;
  final RuleAction action;
  final RuleMatchType matchType;

  /// Domain (`example.com`, `domain:example.com`, `full:...`, `keyword:...`,
  /// `regexp:...`, `geosite:...`) or IP/CIDR (`1.2.3.4`, `10.0.0.0/8`, `geoip:ru`).
  final String pattern;
  final bool enabled;

  CustomRule copyWith({
    RuleAction? action,
    RuleMatchType? matchType,
    String? pattern,
    bool? enabled,
  }) => CustomRule(
    id: id,
    action: action ?? this.action,
    matchType: matchType ?? this.matchType,
    pattern: pattern ?? this.pattern,
    enabled: enabled ?? this.enabled,
  );

  /// Formats [pattern] for Xray's `domain` or `ip` rule list.
  String get xrayPattern {
    final p = pattern.trim();
    if (matchType == RuleMatchType.ip) return p;
    if (p.startsWith('domain:') ||
        p.startsWith('full:') ||
        p.startsWith('keyword:') ||
        p.startsWith('regexp:') ||
        p.startsWith('geosite:')) {
      return p;
    }
    return 'domain:$p';
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'action': action.name,
    'matchType': matchType.name,
    'pattern': pattern,
    'enabled': enabled,
  };

  static CustomRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString() ?? '';
    final pattern = raw['pattern']?.toString().trim() ?? '';
    if (id.isEmpty || pattern.isEmpty) return null;
    final action = RuleAction.values.firstWhere(
      (a) => a.name == raw['action'],
      orElse: () => RuleAction.direct,
    );
    final matchType = RuleMatchType.values.firstWhere(
      (m) => m.name == raw['matchType'],
      orElse: () => RuleMatchType.domain,
    );
    return CustomRule(
      id: id,
      action: action,
      matchType: matchType,
      pattern: pattern,
      enabled: raw['enabled'] != false,
    );
  }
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
  bool applyRoutingToJsonProfiles = false;
  bool sniffingRouteOnly = false;
  List<CustomRule> customRules = const [];
  int get customRuleCount => customRules.where((r) => r.enabled).length;

  SplitTunnelMode splitTunnelMode = SplitTunnelMode.all;
  List<String> splitTunnelApps = const [];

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
  bool dynamicColor = false;
  ServerSort defaultServerSort = ServerSort.fastest;
  String language = 'English';
  String dismissedUpdateTag = '';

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
    applyRoutingToJsonProfiles =
        p.getBool('applyRoutingToJsonProfiles') ?? applyRoutingToJsonProfiles;
    sniffingRouteOnly = p.getBool('sniffingRouteOnly') ?? sniffingRouteOnly;
    final rawRules = p.getString('customRules');
    if (rawRules != null && rawRules.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawRules);
        if (decoded is List) {
          customRules = decoded
              .map(CustomRule.fromJson)
              .whereType<CustomRule>()
              .toList();
        }
      } catch (_) {}
    }
    splitTunnelMode = pick(
      SplitTunnelMode.values,
      'splitTunnelMode',
      splitTunnelMode,
    );
    final rawSplitApps = p.getStringList('splitTunnelApps');
    if (rawSplitApps != null) {
      splitTunnelApps = rawSplitApps
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
    }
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
    dynamicColor = p.getBool('dynamicColor') ?? dynamicColor;
    defaultServerSort = pick(
      ServerSort.values,
      'defaultServerSort',
      defaultServerSort,
    );
    deviceId = p.getString('deviceId') ?? deviceId;
    dismissedUpdateTag = p.getString('dismissedUpdateTag') ?? dismissedUpdateTag;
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
      ..setBool('applyRoutingToJsonProfiles', applyRoutingToJsonProfiles)
      ..setBool('sniffingRouteOnly', sniffingRouteOnly)
      ..setString(
        'customRules',
        jsonEncode([for (final r in customRules) r.toJson()]),
      )
      ..setString('splitTunnelMode', splitTunnelMode.name)
      ..setStringList('splitTunnelApps', splitTunnelApps)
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
      ..setBool('dynamicColor', dynamicColor)
      ..setString('defaultServerSort', defaultServerSort.name)
      ..setString('deviceId', deviceId)
      ..setString('dismissedUpdateTag', dismissedUpdateTag);
  }
}
