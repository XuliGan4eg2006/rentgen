import 'dart:convert';

import '../core/geo.dart';
import '../core/share_link.dart';

/// Transient state of a latency check; never persisted.
enum PingStatus { idle, queued, testing }

enum ServerKind {
  /// Imported from a share link; [Server.config] holds one outbound.
  link,

  /// Full Xray JSON config from a subscription; run as-is (with app overrides).
  json,
}

const _nonProxyProtocols = {'freedom', 'blackhole', 'dns', 'loopback'};

/// A connectable profile: a single outbound or a complete Xray config.
class Server {
  Server({
    required this.id,
    required this.name,
    required this.kind,
    required this.config,
    this.subscriptionId,
    this.raw,
    this.pingMs,
    this.pingFailed = false,
    this.favorite = false,
    this.exitGeo,
    this.edited = false,
  }) {
    _derive();
  }

  final String id;
  final String name;
  final ServerKind kind;
  final Map<String, dynamic> config;
  final String? subscriptionId;

  /// Original share link, when imported from one.
  final String? raw;

  /// Last proxy request latency in ms; null when untested or failed (see [pingFailed]).
  final int? pingMs;
  final bool pingFailed;
  final bool favorite;

  /// Where traffic exits, learned after a successful connection.
  final IpGeo? exitGeo;

  /// Config was edited by hand.
  final bool edited;

  // ---- Derived display data ----
  late final Map<String, dynamic> primary;
  late final List<Map<String, dynamic>> proxyOutbounds;
  late final String protocol;
  late final String transport;
  late final String security;
  late final String address;
  late final int port;
  late final String? countryCode;
  late final String? balancer;

  void _derive() {
    if (kind == ServerKind.link) {
      proxyOutbounds = [config];
    } else {
      final outs = ((config['outbounds'] as List?) ?? const [])
          .whereType<Map>()
          .map((m) => m.cast<String, dynamic>())
          .toList();
      proxyOutbounds = outs
          .where((o) => !_nonProxyProtocols.contains(o['protocol']))
          .toList();
    }
    primary = proxyOutbounds.firstWhere(
      (o) => o['tag'] == 'proxy',
      orElse: () =>
          proxyOutbounds.isEmpty ? <String, dynamic>{} : proxyOutbounds.first,
    );

    protocol = switch (primary['protocol']) {
      'vless' => 'VLESS',
      'vmess' => 'VMess',
      'trojan' => 'Trojan',
      'shadowsocks' => 'Shadowsocks',
      'hysteria' || 'hysteria2' => 'Hysteria2',
      'wireguard' => 'WireGuard',
      'socks' => 'SOCKS',
      'http' => 'HTTP',
      final p => (p ?? '—').toString(),
    };
    final ss = (primary['streamSettings'] as Map?) ?? const {};
    transport = switch ((ss['network'] ?? 'tcp').toString()) {
      'tcp' || 'raw' => 'TCP',
      'ws' => 'WS',
      'grpc' => 'gRPC',
      'xhttp' || 'splithttp' => 'XHTTP',
      'httpupgrade' => 'HTTPUpgrade',
      'kcp' || 'mkcp' => 'mKCP',
      'http' || 'h2' => 'H2',
      final n => n.toUpperCase(),
    };
    if (primary['protocol'] == 'shadowsocks') {
      security = (_server?['method'] ?? '—').toString();
    } else {
      security = switch ((ss['security'] ?? 'none').toString()) {
        'reality' => 'Reality',
        'tls' => 'TLS',
        'none' => 'None',
        final s => s,
      };
    }
    address = (_server?['address'] ?? '—').toString();
    port = int.tryParse('${_server?['port']}') ?? 0;
    countryCode = countryCodeFromFlag(name) ?? exitGeo?.countryCode;

    final balancers =
        (((config['routing'] as Map?)?['balancers']) as List?) ?? const [];
    if (kind == ServerKind.json && balancers.isNotEmpty) {
      balancer =
          (((balancers.first as Map)['strategy'] as Map?)?['type'] ?? 'random')
              .toString();
    } else {
      balancer = null;
    }
  }

  Map? get _server {
    final s = (primary['settings'] as Map?) ?? const {};
    final list = (s['vnext'] ?? s['servers']) as List?;
    if (list != null && list.isNotEmpty) return list.first as Map;
    if (s['address'] != null) return s; // xray "simplified" outbound form
    return null;
  }

  Map get _user {
    final users = (_server?['users'] as List?) ?? const [];
    return users.isEmpty ? (_server ?? const {}) : users.first as Map;
  }

  Map get _stream => (primary['streamSettings'] as Map?) ?? const {};
  Map get _securitySettings =>
      (_stream['realitySettings'] as Map?) ??
      (_stream['tlsSettings'] as Map?) ??
      const {};

  bool get isBalancer => proxyOutbounds.length > 1;
  Country? get country => countryByCode(countryCode);

  /// Name without flag emoji, for compact places.
  String get shortName => stripFlags(name);

  /// Label next to the map pin.
  String get placeLabel => exitGeo?.city ?? country?.name ?? shortName;

  /// Map position: real exit location if known, else the country anchor.
  double? get lat => exitGeo?.lat ?? country?.lat;
  double? get lon => exitGeo?.lon ?? country?.lon;

  String get endpoint =>
      isBalancer ? '${proxyOutbounds.length} servers' : '$address:$port';

  String get stack => isBalancer
      ? '$protocol · $transport · balancer'
      : '$protocol · $transport · $security';

  /// Unique endpoints, used for latency tests.
  List<(String, int)> get endpoints {
    final seen = <String>{};
    final out = <(String, int)>[];
    for (final o in proxyOutbounds) {
      final s = (o['settings'] as Map?) ?? const {};
      final list = (s['vnext'] ?? s['servers']) as List?;
      final first = list != null && list.isNotEmpty
          ? list.first as Map
          : (s['address'] != null ? s : null);
      if (first == null) continue;
      final a = first['address']?.toString(),
          p = int.tryParse('${first['port']}');
      if (a == null || p == null) continue;
      if (seen.add('$a:$p')) out.add((a, p));
    }
    return out;
  }

  /// Key/value pairs for the details panel. The bool marks secrets.
  List<(String, String, bool)> get details {
    final rows = <(String, String, bool)>[];
    void add(String k, Object? v, {bool secret = false}) {
      if (v == null) return;
      final s = v is List ? v.join(', ') : v.toString();
      if (s.isNotEmpty) rows.add((k, s, secret));
    }

    if (isBalancer) {
      add('Outbounds', '${proxyOutbounds.length}');
      add('Balancer', balancer);
    }
    add('Address', isBalancer ? '$address (first)' : address);
    add('Port', port == 0 ? null : port);
    add('UUID', _user['id'], secret: true);
    add('Password', _server?['password'], secret: true);
    add('Flow', _user['flow']);
    final grpc = _stream['grpcSettings'] as Map?;
    add('Service name', grpc?['serviceName']);
    final xhttp = _stream['xhttpSettings'] as Map?;
    add('Path', xhttp?['path'] ?? (_stream['wsSettings'] as Map?)?['path']);
    add('Mode', xhttp?['mode']);
    add('SNI', _securitySettings['serverName']);
    add('Fingerprint', _securitySettings['fingerprint']);
    add('ALPN', _securitySettings['alpn']);
    add('Public key', _securitySettings['publicKey'], secret: true);
    add('Short ID', _securitySettings['shortId'], secret: true);
    if (kind == ServerKind.json) {
      final rules =
          (((config['routing'] as Map?)?['rules']) as List?)?.length ?? 0;
      add('Routing', 'from subscription · $rules rules');
    }
    return rows;
  }

  /// Share link: the original if we have one, otherwise rebuilt from the outbound.
  String? get shareLink => raw ?? outboundToLink(primary, name);

  Server copyWith({
    int? pingMs,
    bool clearPing = false,
    bool? pingFailed,
    bool? favorite,
    IpGeo? exitGeo,
    Map<String, dynamic>? config,
    bool? edited,
  }) => Server(
    id: id,
    name: name,
    kind: kind,
    config: config ?? this.config,
    subscriptionId: subscriptionId,
    raw: config != null ? null : raw,
    pingMs: clearPing ? null : (pingMs ?? this.pingMs),
    pingFailed: pingFailed ?? (clearPing ? false : this.pingFailed),
    favorite: favorite ?? this.favorite,
    exitGeo: exitGeo ?? this.exitGeo,
    edited: edited ?? this.edited,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'config': config,
    'subscriptionId': ?subscriptionId,
    'raw': ?raw,
    'pingMs': ?pingMs,
    if (pingFailed) 'pingFailed': true,
    if (favorite) 'favorite': true,
    if (exitGeo != null) 'exitGeo': exitGeo!.toJson(),
    if (edited) 'edited': true,
  };

  static Server fromJson(Map<String, dynamic> j) => Server(
    id: j['id'] as String,
    name: j['name'] as String,
    kind: ServerKind.values.byName(j['kind'] as String),
    config: (j['config'] as Map).cast<String, dynamic>(),
    subscriptionId: j['subscriptionId'] as String?,
    raw: j['raw'] as String?,
    pingMs: j['pingMs'] as int?,
    pingFailed: j['pingFailed'] == true,
    favorite: j['favorite'] == true,
    exitGeo: IpGeo.fromJson(j['exitGeo']),
    edited: j['edited'] == true,
  );

  String prettyConfig() => const JsonEncoder.withIndent('  ').convert(config);
}

class GeoPoint {
  const GeoPoint(this.lat, this.lon);
  final double lat;
  final double lon;
}

class Subscription {
  Subscription({
    required this.id,
    required this.name,
    required this.url,
    this.updatedAt,
    this.updateIntervalHours = 12,
    this.upload,
    this.download,
    this.total,
    this.expire,
    this.lastError,
    Map<String, String>? headers,
  }) : headers = headers ?? <String, String>{};

  final String id;
  String name;
  String url;
  DateTime? updatedAt;
  int updateIntervalHours;
  int? upload;
  int? download;
  int? total;
  DateTime? expire;
  String? lastError;

  /// Extra request headers sent when the subscription is fetched, by
  /// lowercase name. Empty means the app default alone (`User-Agent`).
  final Map<String, String> headers;

  bool get isDue =>
      updatedAt == null ||
      DateTime.now().difference(updatedAt!) >
          Duration(hours: updateIntervalHours.clamp(1, 24 * 7));

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'url': url,
    'updatedAt': updatedAt?.millisecondsSinceEpoch,
    'updateIntervalHours': updateIntervalHours,
    'upload': ?upload,
    'download': ?download,
    'total': ?total,
    'expire': expire?.millisecondsSinceEpoch,
    'lastError': ?lastError,
    'headers': headers,
  };

  static Subscription fromJson(Map<String, dynamic> j) => Subscription(
    id: j['id'] as String,
    name: j['name'] as String,
    url: j['url'] as String,
    updatedAt: j['updatedAt'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(j['updatedAt'] as int),
    updateIntervalHours: (j['updateIntervalHours'] as int?) ?? 12,
    upload: j['upload'] as int?,
    download: j['download'] as int?,
    total: j['total'] as int?,
    expire: j['expire'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(j['expire'] as int),
    lastError: j['lastError'] as String?,
    headers: _readHeaders(j['headers']),
  );

  /// Stored headers, dropping anything that is not a string pair.
  static Map<String, String> _readHeaders(Object? stored) {
    if (stored is! Map) return <String, String>{};
    return {
      for (final entry in stored.entries)
        if (entry.key is String && entry.value is String)
          entry.key as String: entry.value as String,
    };
  }
}
