import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/latency.dart';
import '../l10n/app_strings.dart';
import '../models/log_entry.dart';
import '../models/server_sort.dart';

export '../l10n/app_strings.dart' show AppLanguage;

enum ConnectionMode {
  systemProxy,
  tun;

  String get label => switch (this) {
    ConnectionMode.systemProxy => tr(
      'System proxy',
      ru: 'Системный прокси',
      zh: '系统代理',
    ),
    ConnectionMode.tun => tr('TUN (full VPN)', ru: 'TUN (полный VPN)', zh: 'TUN（全局 VPN）'),
  };
}

enum RoutingPreset {
  bypassLanAndCountry,
  bypassLan,
  global,
  rulesOnly;

  String get label => switch (this) {
    RoutingPreset.bypassLanAndCountry => tr(
      'Bypass LAN & local country',
      ru: 'Обход LAN и локальной страны',
      zh: '绕过局域网和本地国家',
    ),
    RoutingPreset.bypassLan => tr(
      'Bypass LAN',
      ru: 'Обход LAN',
      zh: '绕过局域网',
    ),
    RoutingPreset.global => tr(
      'Proxy everything',
      ru: 'Проксировать всё',
      zh: '全局代理',
    ),
    RoutingPreset.rulesOnly => tr(
      'Custom rules only',
      ru: 'Только свои правила',
      zh: '仅自定义规则',
    ),
  };
}

enum DomainStrategy {
  asIs('AsIs'),
  ipIfNonMatch('IPIfNonMatch'),
  ipOnDemand('IPOnDemand');

  const DomainStrategy(this.label);
  final String label;
}

enum CoreLogLevel {
  debug(LogLevel.debug),
  info(LogLevel.info),
  warning(LogLevel.warning),
  error(LogLevel.error),
  none(null);

  const CoreLogLevel(this.level);
  final LogLevel? level;

  String get label => switch (this) {
    CoreLogLevel.debug => tr('Debug', ru: 'Отладка', zh: '调试'),
    CoreLogLevel.info => tr('Info', ru: 'Инфо', zh: '信息'),
    CoreLogLevel.warning => tr('Warning', ru: 'Предупреждения', zh: '警告'),
    CoreLogLevel.error => tr('Error', ru: 'Ошибки', zh: '错误'),
    CoreLogLevel.none => tr('None', ru: 'Выкл', zh: '无'),
  };
}

enum RuleAction {
  proxy,
  direct,
  block;

  String get label => switch (this) {
    RuleAction.proxy => tr('Proxy', ru: 'Прокси', zh: '代理'),
    RuleAction.direct => tr('Direct', ru: 'Напрямую', zh: '直连'),
    RuleAction.block => tr('Block', ru: 'Блок', zh: '拦截'),
  };
}

enum RuleMatchType {
  domain,
  ip;

  String get label => switch (this) {
    RuleMatchType.domain => tr('Domain', ru: 'Домен', zh: '域名'),
    RuleMatchType.ip => tr('IP / CIDR', ru: 'IP / CIDR', zh: 'IP / CIDR'),
  };
}

/// Android per-app VPN split tunneling mode.
enum SplitTunnelMode {
  all,
  bypass,
  only;

  String get label => switch (this) {
    SplitTunnelMode.all => tr('All apps', ru: 'Все приложения', zh: '所有应用'),
    SplitTunnelMode.bypass => tr(
      'Bypass selected',
      ru: 'Обход выбранных',
      zh: '绕过所选应用',
    ),
    SplitTunnelMode.only => tr(
      'Only selected',
      ru: 'Только выбранные',
      zh: '仅代理所选应用',
    ),
  };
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
  AppLanguage language = AppLanguage.en;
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
    language = AppLanguage.parse(p.getString('language'));
    L10n.setLanguage(language);
    deviceId = p.getString('deviceId') ?? deviceId;
    dismissedUpdateTag = p.getString('dismissedUpdateTag') ?? dismissedUpdateTag;
    _validateSettings();
    notifyListeners();
  }

  /// Applies [change] and persists every field.
  void update(void Function(SettingsStore s) change) {
    change(this);
    _validateSettings();
    L10n.setLanguage(language);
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
      ..setString('language', language.code)
      ..setString('deviceId', deviceId)
      ..setString('dismissedUpdateTag', dismissedUpdateTag);
  }
}
