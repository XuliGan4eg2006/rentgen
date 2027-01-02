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

/// Environment passed to `xray` subprocesses so Xray never inherits shell
/// proxy variables (`http_proxy`, `ALL_PROXY`, etc.) from the host.
Map<String, String> xrayProcessEnvironment(String assetDir) => {
  'XRAY_LOCATION_ASSET': assetDir,
  'HTTP_PROXY': '',
  'HTTPS_PROXY': '',
  'ALL_PROXY': '',
  'http_proxy': '',
  'https_proxy': '',
  'all_proxy': '',
  'NO_PROXY': '*',
  'no_proxy': '*',
};

/// Migrates a single outbound from Xray's legacy `settings.vnext` /
/// `settings.servers` array form (removed in Xray 26.12.31) to flat `settings`
/// (`address`, `port`, user fields directly inside `settings`).
///
/// Leaves already-flat outbounds and unrelated protocols untouched.
void normalizeXrayOutbound(Map<String, dynamic> outbound) {
  final proto = outbound['protocol']?.toString().toLowerCase();
  final rawSettings = outbound['settings'];
  if (rawSettings is! Map) return;
  final settings = rawSettings.cast<String, dynamic>();

  if (proto == 'vless' || proto == 'vmess') {
    final vnext = settings['vnext'];
    if (vnext is List && vnext.isNotEmpty && vnext.first is Map) {
      final server = (vnext.first as Map).cast<String, dynamic>();
      final users = server['users'];
      final user = (users is List && users.isNotEmpty && users.first is Map)
          ? (users.first as Map).cast<String, dynamic>()
          : const <String, dynamic>{};
      final flat = <String, dynamic>{
        for (final entry in settings.entries)
          if (entry.key != 'vnext') entry.key: entry.value,
      };
      for (final key in const ['address', 'port']) {
        if (server.containsKey(key) && !flat.containsKey(key)) {
          flat[key] = server[key];
        }
      }
      for (final entry in user.entries) {
        flat.putIfAbsent(entry.key, () => entry.value);
      }
      outbound['settings'] = flat;
    }
    return;
  }

  if (proto == 'trojan' ||
      proto == 'shadowsocks' ||
      proto == 'socks' ||
      proto == 'http') {
    final servers = settings['servers'];
    if (servers is List && servers.isNotEmpty && servers.first is Map) {
      final server = (servers.first as Map).cast<String, dynamic>();
      final users = server['users'];
      final user = (users is List && users.isNotEmpty && users.first is Map)
          ? (users.first as Map).cast<String, dynamic>()
          : const <String, dynamic>{};
      final flat = <String, dynamic>{
        for (final entry in settings.entries)
          if (entry.key != 'servers') entry.key: entry.value,
      };
      for (final entry in server.entries) {
        if (entry.key == 'users') continue;
        flat.putIfAbsent(entry.key, () => entry.value);
      }
      for (final entry in user.entries) {
        flat.putIfAbsent(entry.key, () => entry.value);
      }
      outbound['settings'] = flat;
    }
  }
}

/// Normalizes all outbounds in [config] for Xray 26.12+ compatibility.
void normalizeXrayConfig(Map<String, dynamic> config) {
  final outbounds = config['outbounds'];
  if (outbounds is! List) return;
  for (final ob in outbounds) {
    if (ob is Map<String, dynamic>) {
      normalizeXrayOutbound(ob);
    } else if (ob is Map) {
      final cast = ob.cast<String, dynamic>();
      normalizeXrayOutbound(cast);
    }
  }
}

/// Produces the config passed to `xray run`.
Map<String, dynamic> buildRunConfig(Server server, BuildOptions o) {
  final config = server.kind == ServerKind.json
      ? _fromJsonProfile(server, o)
      : _fromLink(server, o);
  normalizeXrayConfig(config);
  return config;
}

/// Produces the config passed to TUN backends:
/// - On Android/iOS/macOS (`linuxAutoRoute: false`, `windowsAutoRoute: false`),
///   the OS VPN extension configures the TUN interface IP/routes natively and
///   hands the fd to Xray.
/// - On Linux desktop (`linuxAutoRoute: true`), Xray-core creates `rentgen0`,
///   assigns `gateway`, installs split-default routes (`0.0.0.0/1`,
///   `128.0.0.0/1`) so every app routes into TUN without overriding the
///   physical `0.0.0.0/0` route, and sets `autoOutboundsInterface: "auto"` to
///   bind Xray's own sockets to the physical NIC via `SO_BINDTODEVICE`.
/// - On Windows desktop (`windowsAutoRoute: true`), Xray-core creates a Wintun
///   adapter (`Rentgen`), assigns `gateway` + `dns`, installs `0.0.0.0/0`, and
///   binds its own outbound sockets via `autoOutboundsInterface: "auto"`.
Map<String, dynamic> buildTunConfig(
  Server server,
  BuildOptions o, {
  bool linuxAutoRoute = false,
  bool windowsAutoRoute = false,
  bool includeIpv6 = false,
}) {
  final c = buildRunConfig(server, o);
  final inbounds = ((c['inbounds'] as List?) ?? const [])
      .whereType<Map>()
      .map((m) => m.cast<String, dynamic>())
      .where((m) => m['protocol'] != 'tun')
      .toList();

  final proxyInboundTags = <String>{
    for (final ib in inbounds)
      if ((ib['protocol'] == 'socks' || ib['protocol'] == 'http') &&
          ib['tag'] != null &&
          ib['tag'].toString().isNotEmpty)
        ib['tag'].toString(),
  };

  final tunSettings = <String, dynamic>{
    'name': windowsAutoRoute
        ? 'Rentgen'
        : linuxAutoRoute
        ? 'rentgen0'
        : 'tun0',
    'mtu': 1500,
    if (linuxAutoRoute) ...{
      'gateway': [
        '172.19.0.1/30',
        if (includeIpv6) 'fdfe:dcba:9876::1/126',
      ],
      'autoSystemRoutingTable': [
        '0.0.0.0/1',
        '128.0.0.0/1',
        if (includeIpv6) ...['::/1', '8000::/1'],
      ],
      'autoOutboundsInterface': 'auto',
    } else if (windowsAutoRoute) ...{
      'desc': 'Rentgen TUN',
      'gateway': ['172.19.0.1/30'],
      'dns': ['1.1.1.1', '8.8.8.8'],
      'autoSystemRoutingTable': ['0.0.0.0/0'],
      'autoOutboundsInterface': 'auto',
    },
  };

  inbounds.insert(0, {
    'tag': 'tun',
    'protocol': 'tun',
    'settings': tunSettings,
    'sniffing': _sniffing(o.settings),
  });
  c['inbounds'] = inbounds;

  // If a JSON profile scopes routing rules to its user-facing socks/http
  // inbound tags, include `tun` in those rules too so TUN traffic uses the
  // same proxy/balancer routing path.
  final routing = c['routing'];
  if (routing is Map && proxyInboundTags.isNotEmpty) {
    final rules = routing['rules'];
    if (rules is List) {
      for (final raw in rules) {
        if (raw is! Map) continue;
        final tags = raw['inboundTag'];
        if (tags is List) {
          final tagStrings = tags.map((t) => t.toString()).toList();
          if (!tagStrings.contains('tun') &&
              tagStrings.any(proxyInboundTags.contains)) {
            raw['inboundTag'] = [...tagStrings, 'tun'];
          }
        }
      }
    }
  }

  // Per Xray-core TUN + DNS/FakeDNS documentation, route port-53 DNS packets
  // entering `tun` to a `dns` outbound (`dns-out`) so Xray's built-in DNS and
  // FakeDNS engine handles resolution and split-DNS rules instead of forwarding
  // raw UDP:53 packets directly.
  if (c['dns'] is Map) {
    final outbounds = ((c['outbounds'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList();
    String? dnsOutTag;
    for (final ob in outbounds) {
      if (ob['protocol']?.toString() == 'dns') {
        dnsOutTag = ob['tag']?.toString();
        break;
      }
    }
    if (dnsOutTag == null || dnsOutTag.isEmpty) {
      dnsOutTag = 'dns-out';
      outbounds.add({
        'tag': dnsOutTag,
        'protocol': 'dns',
        'settings': {'nonIPQuery': 'skip'},
      });
      c['outbounds'] = outbounds;
    }

    final routingMap =
        (c['routing'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    final rules = ((routingMap['rules'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList();
    final hasTunDnsRule = rules.any((r) {
      final tags = r['inboundTag'];
      final port = r['port']?.toString();
      return tags is List &&
          tags.map((t) => t.toString()).contains('tun') &&
          port == '53';
    });
    if (!hasTunDnsRule) {
      rules.insert(0, {
        'type': 'field',
        'inboundTag': ['tun'],
        'port': 53,
        'outboundTag': dnsOutTag,
      });
      routingMap['rules'] = rules;
      c['routing'] = routingMap;
    }
  }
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
