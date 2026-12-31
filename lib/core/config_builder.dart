import 'dart:convert';

import '../models/server.dart';
import '../state/settings.dart';

const _privateCidrs = [
  '10.0.0.0/8',
  '100.64.0.0/10',
  '127.0.0.0/8',
  '169.254.0.0/16',
  '172.16.0.0/12',
  '192.168.0.0/16',
  '224.0.0.0/4',
  '::1/128',
  'fc00::/7',
  'fe80::/10',
];

/// Country-code TLDs to route directly for "bypass local country".
List<String> _countryTlds(String cc) => switch (cc.toUpperCase()) {
  'RU' => ['ru', 'su', 'xn--p1ai'],
  'GB' => ['uk'],
  'BY' => ['by', 'xn--90ais'],
  'UA' => ['ua', 'xn--j1amh'],
  'KZ' => ['kz', 'xn--80ao21a'],
  final c => [c.toLowerCase()],
};

class BuildOptions {
  const BuildOptions({
    required this.settings,
    required this.metricsPort,
    this.apiPort,
    this.hasGeoip = false,
    this.hasGeosite = false,
    this.localCountry,
  });

  final SettingsStore settings;
  final int metricsPort;

  /// Optional local gRPC API port; enabled when the config defines balancers
  /// so the app can query `RoutingService.GetBalancerInfo` / override targets.
  final int? apiPort;
  final bool hasGeoip;
  final bool hasGeosite;

  /// ISO code of the user's country (for "bypass local country").
  final String? localCountry;
}

Map<String, dynamic> _deepCopy(Map<String, dynamic> m) =>
    (jsonDecode(jsonEncode(m)) as Map).cast<String, dynamic>();

String _xrayLogLevel(CoreLogLevel l) => switch (l) {
  CoreLogLevel.debug => 'debug',
  CoreLogLevel.info => 'info',
  CoreLogLevel.warning => 'warning',
  CoreLogLevel.error => 'error',
  CoreLogLevel.none => 'none',
};

Map<String, dynamic> _sniffing(SettingsStore s) => {
  'enabled': true,
  'routeOnly': s.sniffingRouteOnly,
  'destOverride': ['http', 'tls', 'quic', if (s.fakeDns) 'fakedns'],
};

List<Map<String, dynamic>> _localInbounds(SettingsStore s) {
  final listen = s.allowLan ? '0.0.0.0' : '127.0.0.1';
  return [
    {
      'tag': 'socks',
      'listen': listen,
      'port': s.socksPort,
      'protocol': 'socks',
      'settings': {'udp': true, 'auth': 'noauth'},
      'sniffing': _sniffing(s),
    },
    {
      'tag': 'http',
      'listen': listen,
      'port': s.httpPort,
      'protocol': 'http',
      'settings': {'allowTransparent': false},
      'sniffing': _sniffing(s),
    },
  ];
}

List<Map<String, dynamic>> _customXrayRules(
  List<CustomRule> rules, {
  String proxyOutboundTag = 'proxy',
  String? proxyBalancerTag,
}) {
  final out = <Map<String, dynamic>>[];
  for (final r in rules) {
    if (!r.enabled || r.pattern.trim().isEmpty) continue;
    final key = r.matchType == RuleMatchType.ip ? 'ip' : 'domain';
    final entry = <String, dynamic>{
      'type': 'field',
      'ruleTag': 'custom:${r.action.name}:${r.pattern.trim()}',
      key: [r.xrayPattern],
    };
    switch (r.action) {
      case RuleAction.direct:
        entry['outboundTag'] = 'direct';
      case RuleAction.block:
        entry['outboundTag'] = 'block';
      case RuleAction.proxy:
        if (proxyBalancerTag != null && proxyBalancerTag.isNotEmpty) {
          entry['balancerTag'] = proxyBalancerTag;
        } else {
          entry['outboundTag'] = proxyOutboundTag;
        }
    }
    out.add(entry);
  }
  return out;
}

/// Adds logging, traffic stats and the metrics endpoint used by the app.
void _applyAppSections(Map<String, dynamic> c, BuildOptions o) {
  final level = o.settings.logLevel;
  c['log'] = {
    'loglevel': _xrayLogLevel(level),
    'dnsLog': level == CoreLogLevel.debug || level == CoreLogLevel.info,
  };
  c['stats'] = <String, dynamic>{};
  final policy =
      (c['policy'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  final system =
      (policy['system'] as Map?)?.cast<String, dynamic>() ??
      <String, dynamic>{};
  system.addAll({
    'statsInboundUplink': true,
    'statsInboundDownlink': true,
    'statsOutboundUplink': true,
    'statsOutboundDownlink': true,
  });
  policy['system'] = system;
  c['policy'] = policy;
  c['metrics'] = {'tag': 'metrics', 'listen': '127.0.0.1:${o.metricsPort}'};
  final balancers =
      ((c['routing'] as Map?)?['balancers'] as List?) ?? const [];
  if (o.apiPort != null && balancers.isNotEmpty) {
    c['api'] = {
      'tag': 'api',
      'listen': '127.0.0.1:${o.apiPort}',
      'services': ['RoutingService'],
    };
  }
}

/// Produces the config passed to `xray run`.
Map<String, dynamic> buildRunConfig(Server server, BuildOptions o) {
  return server.kind == ServerKind.json
      ? _fromJsonProfile(server, o)
      : _fromLink(server, o);
}

/// Produces the config passed to macOS `PacketTunnelProvider` (`LibXray`),
/// adding the single `tun` inbound required by the system extension.
Map<String, dynamic> buildTunConfig(Server server, BuildOptions o) {
  final c = buildRunConfig(server, o);
  final inbounds = ((c['inbounds'] as List?) ?? const [])
      .whereType<Map>()
      .map((m) => m.cast<String, dynamic>())
      .where((m) => m['protocol'] != 'tun')
      .toList();
  inbounds.insert(0, {
    'tag': 'tun',
    'protocol': 'tun',
    'settings': {'mtu': 1500},
    'sniffing': _sniffing(o.settings),
  });
  c['inbounds'] = inbounds;
  return c;
}

Map<String, dynamic> _fromJsonProfile(Server server, BuildOptions o) {
  final c = _deepCopy(server.config)..remove('remarks');
  final s = o.settings;
  final inbounds = ((c['inbounds'] as List?) ?? const [])
      .whereType<Map>()
      .map((m) => m.cast<String, dynamic>())
      .toList();
  var hasSocks = false, hasHttp = false;
  for (final ib in inbounds) {
    if (ib['protocol'] == 'socks' && !hasSocks) {
      hasSocks = true;
      ib['port'] = s.socksPort;
      ib['listen'] = s.allowLan ? '0.0.0.0' : '127.0.0.1';
      if (s.sniffingRouteOnly && ib['sniffing'] is Map) {
        (ib['sniffing'] as Map)['routeOnly'] = true;
      }
    } else if (ib['protocol'] == 'http' && !hasHttp) {
      hasHttp = true;
      ib['port'] = s.httpPort;
      ib['listen'] = s.allowLan ? '0.0.0.0' : '127.0.0.1';
      if (s.sniffingRouteOnly && ib['sniffing'] is Map) {
        (ib['sniffing'] as Map)['routeOnly'] = true;
      }
    }
  }
  final ours = _localInbounds(s);
  if (!hasSocks) inbounds.add(ours[0]);
  if (!hasHttp) inbounds.add(ours[1]);
  c['inbounds'] = inbounds;

  if (s.applyRoutingToJsonProfiles) {
    _injectUserRoutingIntoJson(c, server, o);
  }
  _applyAppSections(c, o);
  return c;
}

/// Prepends user custom rules (and optional AdBlock / LAN bypass) into a JSON
/// profile right after any internal inbound-scoped rules (such as `dns-in` or
/// loopback failover tiers like `lo-in-1` / `bs-fallback`).
void _injectUserRoutingIntoJson(
  Map<String, dynamic> c,
  Server server,
  BuildOptions o,
) {
  final s = o.settings;
  final outbounds = ((c['outbounds'] as List?) ?? const [])
      .whereType<Map>()
      .map((m) => m.cast<String, dynamic>())
      .toList();
  final tags = {for (final ob in outbounds) ob['tag']?.toString()};
  if (!tags.contains('direct')) {
    outbounds.add({'tag': 'direct', 'protocol': 'freedom'});
  }
  if (!tags.contains('block')) {
    outbounds.add({'tag': 'block', 'protocol': 'blackhole'});
  }
  c['outbounds'] = outbounds;

  final routing =
      (c['routing'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  final balancers = ((routing['balancers'] as List?) ?? const [])
      .whereType<Map>()
      .toList();
  final primaryBalancer = balancers.isNotEmpty
      ? balancers.first['tag']?.toString()
      : null;
  final primaryOutbound = server.primary['tag']?.toString() ?? 'proxy';

  final bypassLan =
      s.routingPreset == RoutingPreset.bypassLan ||
      s.routingPreset == RoutingPreset.bypassLanAndCountry;
  final cc = o.localCountry;
  final bypassCountry =
      s.routingPreset == RoutingPreset.bypassLanAndCountry && cc != null;
  final tlds = bypassCountry ? _countryTlds(cc) : const <String>[];
  final countryDomains = [for (final t in tlds) 'regexp:.*\\.$t\$'];

  final injected = <Map<String, dynamic>>[
    ..._customXrayRules(
      s.customRules,
      proxyOutboundTag: primaryOutbound,
      proxyBalancerTag: primaryBalancer,
    ),
    if (s.blockAds && o.hasGeosite)
      {
        'type': 'field',
        'ruleTag': 'app:block-ads',
        'domain': ['geosite:category-ads-all'],
        'outboundTag': 'block',
      },
    if (bypassLan) ...[
      {
        'type': 'field',
        'ruleTag': 'app:bypass-lan-ip',
        'ip': _privateCidrs,
        'outboundTag': 'direct',
      },
      {
        'type': 'field',
        'ruleTag': 'app:bypass-lan-domain',
        'domain': ['localhost', 'regexp:.*\\.local\$'],
        'outboundTag': 'direct',
      },
    ],
    if (countryDomains.isNotEmpty)
      {
        'type': 'field',
        'ruleTag': 'app:bypass-country-tld',
        'domain': countryDomains,
        'outboundTag': 'direct',
      },
    if (bypassCountry && o.hasGeoip)
      {
        'type': 'field',
        'ruleTag': 'app:bypass-country-ip',
        'ip': ['geoip:${cc.toLowerCase()}'],
        'outboundTag': 'direct',
      },
  ];
  if (injected.isEmpty) return;

  final existing = ((routing['rules'] as List?) ?? const [])
      .whereType<Map>()
      .map((m) => m.cast<String, dynamic>())
      .toList();

  // Keep leading internal inbound-only rules (e.g. `dns-in`, `lo-in-1`,
  // `bs-fallback`) ahead of user rules so loopback failover chains stay intact.
  var insertAt = 0;
  while (insertAt < existing.length) {
    final rule = existing[insertAt];
    final hasInboundOnly =
        rule['inboundTag'] is List &&
        rule['domain'] == null &&
        rule['ip'] == null;
    if (!hasInboundOnly) break;
    insertAt++;
  }
  existing.insertAll(insertAt, injected);
  routing['rules'] = existing;
  c['routing'] = routing;
}

Map<String, dynamic> _fromLink(Server server, BuildOptions o) {
  final s = o.settings;
  final outbound = _deepCopy(server.config)..['tag'] = 'proxy';
  final cc = o.localCountry;
  final bypassCountry =
      s.routingPreset == RoutingPreset.bypassLanAndCountry && cc != null;
  final tlds = bypassCountry ? _countryTlds(cc) : const <String>[];
  final countryDomains = [for (final t in tlds) 'regexp:.*\\.$t\$'];
  final bypassLan =
      s.routingPreset == RoutingPreset.bypassLan ||
      s.routingPreset == RoutingPreset.bypassLanAndCountry;

  final rules = <Map<String, dynamic>>[
    {'type': 'field', 'inboundTag': ['dns-in'], 'outboundTag': 'proxy'},
    ..._customXrayRules(s.customRules, proxyOutboundTag: 'proxy'),
    if (s.blockAds && o.hasGeosite)
      {
        'type': 'field',
        'domain': ['geosite:category-ads-all'],
        'outboundTag': 'block',
      },
    if (bypassLan) ...[
      {'type': 'field', 'ip': _privateCidrs, 'outboundTag': 'direct'},
      {
        'type': 'field',
        'domain': ['localhost', 'regexp:.*\\.local\$'],
        'outboundTag': 'direct',
      },
    ],
    if (countryDomains.isNotEmpty)
      {'type': 'field', 'domain': countryDomains, 'outboundTag': 'direct'},
    if (bypassCountry && o.hasGeoip)
      {
        'type': 'field',
        'ip': ['geoip:${cc.toLowerCase()}'],
        'outboundTag': 'direct',
      },
  ];

  final c = <String, dynamic>{
    'inbounds': _localInbounds(s),
    'outbounds': [
      outbound,
      {'tag': 'direct', 'protocol': 'freedom'},
      {'tag': 'block', 'protocol': 'blackhole'},
    ],
    'dns': {
      'tag': 'dns-in',
      'servers': [
        if (s.fakeDns) 'fakedns',
        s.remoteDns,
        if (countryDomains.isNotEmpty)
          {
            'address': s.directDns,
            'domains': countryDomains,
            'skipFallback': true,
          },
      ],
    },
    if (s.fakeDns)
      'fakedns': [
        {'ipPool': '198.18.0.0/15', 'poolSize': 65535},
      ],
    'routing': {'domainStrategy': s.domainStrategy.label, 'rules': rules},
  };
  _applyAppSections(c, o);
  return c;
}
