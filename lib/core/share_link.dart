import 'dart:convert';

/// Thrown when a share link cannot be turned into an outbound.
class ShareLinkException implements Exception {
  ShareLinkException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A share link turned into an Xray outbound.
class ParsedLink {
  ParsedLink(this.name, this.outbound, this.raw);
  final String name;
  final Map<String, dynamic> outbound;
  final String raw;
}

const supportedSchemes = ['vless', 'vmess', 'trojan', 'ss'];

final _linkRe = RegExp(r'^(vless|vmess|trojan|ss|hysteria2|hy2|tuic|wireguard)://', caseSensitive: false);

bool looksLikeShareLink(String s) => _linkRe.hasMatch(s.trim());

String _decodeB64(String s) {
  var t = s.trim().replaceAll('-', '+').replaceAll('_', '/').replaceAll(RegExp(r'\s'), '');
  t = t.padRight((t.length + 3) ~/ 4 * 4, '=');
  return utf8.decode(base64.decode(t), allowMalformed: true);
}

/// Decodes base64 text if it looks like base64, otherwise returns null.
String? tryDecodeBase64(String s) {
  final t = s.trim();
  if (t.isEmpty || !RegExp(r'^[A-Za-z0-9+/=_\-\s]+$').hasMatch(t)) return null;
  try {
    return _decodeB64(t);
  } catch (_) {
    return null;
  }
}

ParsedLink parseShareLink(String link) {
  final raw = link.trim();
  final scheme = raw.substring(0, raw.indexOf('://')).toLowerCase();
  switch (scheme) {
    case 'vless':
      return _parseVlessTrojan(raw, 'vless');
    case 'trojan':
      return _parseVlessTrojan(raw, 'trojan');
    case 'vmess':
      return _parseVmess(raw);
    case 'ss':
      return _parseShadowsocks(raw);
    default:
      throw ShareLinkException('Unsupported protocol: $scheme');
  }
}

String _fragmentName(Uri u, String fallback) {
  if (u.fragment.isEmpty) return fallback;
  try {
    return Uri.decodeComponent(u.fragment);
  } catch (_) {
    return u.fragment;
  }
}

String _host(Uri u) => u.host.startsWith('[') ? u.host.substring(1, u.host.length - 1) : u.host;

ParsedLink _parseVlessTrojan(String raw, String protocol) {
  final u = Uri.parse(raw);
  final q = u.queryParameters;
  final cred = Uri.decodeComponent(u.userInfo);
  if (cred.isEmpty || u.host.isEmpty || !u.hasPort) {
    throw ShareLinkException('Malformed $protocol link');
  }
  final host = _host(u);
  final Map<String, dynamic> settings = protocol == 'vless'
      ? {
          'address': host,
          'port': u.port,
          'id': cred,
          'encryption': q['encryption']?.isNotEmpty == true
              ? q['encryption']
              : 'none',
          if (q['flow']?.isNotEmpty == true) 'flow': q['flow'],
        }
      : {'address': host, 'port': u.port, 'password': cred};
  final outbound = {
    'tag': 'proxy',
    'protocol': protocol,
    'settings': settings,
    'streamSettings': buildStreamSettings(
      network: q['type'] ?? 'tcp',
      security: q['security'] ?? (protocol == 'trojan' ? 'tls' : 'none'),
      params: q,
      fallbackSni: host,
    ),
  };
  return ParsedLink(_fragmentName(u, host), outbound, raw);
}

ParsedLink _parseVmess(String raw) {
  final body = raw.substring('vmess://'.length);
  final Map j;
  try {
    j = jsonDecode(_decodeB64(body.split('#').first)) as Map;
  } catch (_) {
    throw ShareLinkException('Malformed vmess link');
  }
  String s(String k) => (j[k] ?? '').toString();
  final host = s('add');
  final port = int.tryParse(s('port'));
  if (host.isEmpty || port == null) throw ShareLinkException('Malformed vmess link');
  final params = <String, String>{
    'headerType': s('type'),
    'host': s('host'),
    'path': s('path'),
    'sni': s('sni'),
    'alpn': s('alpn'),
    'fp': s('fp'),
    'serviceName': s('net') == 'grpc' ? s('path') : '',
    'mode': s('type') == 'multi' ? 'multi' : '',
  };
  final outbound = {
    'tag': 'proxy',
    'protocol': 'vmess',
    'settings': {
      'address': host,
      'port': port,
      'id': s('id'),
      'alterId': int.tryParse(s('aid')) ?? 0,
      'security': s('scy').isEmpty ? 'auto' : s('scy'),
    },
    'streamSettings': buildStreamSettings(
      network: s('net').isEmpty ? 'tcp' : s('net'),
      security: s('tls') == 'tls' ? 'tls' : 'none',
      params: params,
      fallbackSni: s('host').isNotEmpty ? s('host') : host,
    ),
  };
  final name = s('ps').isNotEmpty ? s('ps') : host;
  return ParsedLink(name, outbound, raw);
}

ParsedLink _parseShadowsocks(String raw) {
  var rest = raw.substring('ss://'.length);
  var name = '';
  final hash = rest.indexOf('#');
  if (hash >= 0) {
    name = Uri.decodeComponent(rest.substring(hash + 1));
    rest = rest.substring(0, hash);
  }
  rest = rest.split('?').first.replaceAll(RegExp(r'/$'), '');
  String method, password, hostPort;
  if (rest.contains('@')) {
    final at = rest.lastIndexOf('@');
    var userInfo = Uri.decodeComponent(rest.substring(0, at));
    if (!userInfo.contains(':')) userInfo = _decodeB64(userInfo);
    final c = userInfo.indexOf(':');
    method = userInfo.substring(0, c);
    password = userInfo.substring(c + 1);
    hostPort = rest.substring(at + 1);
  } else {
    final decoded = _decodeB64(rest);
    final at = decoded.lastIndexOf('@');
    final userInfo = decoded.substring(0, at);
    final c = userInfo.indexOf(':');
    method = userInfo.substring(0, c);
    password = userInfo.substring(c + 1);
    hostPort = decoded.substring(at + 1);
  }
  final colon = hostPort.lastIndexOf(':');
  var host = hostPort.substring(0, colon);
  if (host.startsWith('[')) host = host.substring(1, host.length - 1);
  final port = int.tryParse(hostPort.substring(colon + 1));
  if (port == null || host.isEmpty) throw ShareLinkException('Malformed ss link');
  return ParsedLink(
    name.isEmpty ? host : name,
    {
      'tag': 'proxy',
      'protocol': 'shadowsocks',
      'settings': {
        'address': host,
        'port': port,
        'method': method,
        'password': password,
      },
    },
    raw,
  );
}

Map<String, dynamic> buildStreamSettings({
  required String network,
  required String security,
  required Map<String, String> params,
  required String fallbackSni,
}) {
  String? p(String k) {
    final v = params[k];
    return v == null || v.isEmpty ? null : v;
  }

  var net = network.toLowerCase();
  if (net == 'splithttp') net = 'xhttp';
  if (net == 'h2') net = 'http';
  final ss = <String, dynamic>{'network': net};

  switch (net) {
    case 'tcp' || 'raw':
      if (p('headerType') == 'http') {
        ss['tcpSettings'] = {
          'header': {
            'type': 'http',
            'request': {
              'path': [p('path') ?? '/'],
              'headers': {
                if (p('host') != null) 'Host': p('host')!.split(','),
              },
            },
          },
        };
      }
    case 'ws':
      ss['wsSettings'] = {'path': p('path') ?? '/', 'host': ?p('host')};
    case 'httpupgrade':
      ss['httpupgradeSettings'] = {'path': p('path') ?? '/', 'host': ?p('host')};
    case 'grpc':
      ss['grpcSettings'] = {
        'serviceName': p('serviceName') ?? '',
        'authority': ?p('authority'),
        'multiMode': p('mode') == 'multi',
      };
    case 'xhttp':
      Map<String, dynamic>? extra;
      if (p('extra') != null) {
        try {
          extra = (jsonDecode(p('extra')!) as Map).cast<String, dynamic>();
        } catch (_) {}
      }
      ss['xhttpSettings'] = {
        'path': p('path') ?? '/',
        'host': ?p('host'),
        'mode': p('mode') ?? 'auto',
        'extra': ?extra,
      };
    case 'kcp':
      ss['kcpSettings'] = {
        'header': {'type': p('headerType') ?? 'none'},
        'seed': ?p('seed'),
      };
    case 'http':
      ss['httpSettings'] = {
        'path': p('path') ?? '/',
        if (p('host') != null) 'host': p('host')!.split(','),
      };
  }

  final sec = security.toLowerCase();
  if (sec == 'tls') {
    ss['security'] = 'tls';
    ss['tlsSettings'] = {
      'serverName': p('sni') ?? p('host') ?? fallbackSni,
      'fingerprint': ?p('fp'),
      if (p('alpn') != null) 'alpn': p('alpn')!.split(','),
      if (p('allowInsecure') == '1' || p('insecure') == '1') 'allowInsecure': true,
    };
  } else if (sec == 'reality') {
    ss['security'] = 'reality';
    ss['realitySettings'] = {
      'serverName': p('sni') ?? fallbackSni,
      'fingerprint': p('fp') ?? 'chrome',
      'publicKey': p('pbk') ?? '',
      'shortId': p('sid') ?? '',
      'spiderX': ?p('spx'),
      'mldsa65Verify': ?p('pqv'),
    };
  } else {
    ss['security'] = 'none';
  }
  return ss;
}

/// Builds a share link back from a VLESS / Trojan / VMess / Shadowsocks outbound.
String? outboundToLink(Map<String, dynamic> o, String name) {
  final protocol = o['protocol'] as String?;
  final settings = (o['settings'] as Map?) ?? const {};
  final ss = (o['streamSettings'] as Map?) ?? const {};
  final net = (ss['network'] ?? 'tcp').toString();
  final sec = (ss['security'] ?? 'none').toString();
  final tls = (ss['tlsSettings'] as Map?) ?? const {};
  final reality = (ss['realitySettings'] as Map?) ?? const {};

  Map<String, String> streamParams() {
    final q = <String, String>{'type': net, 'security': sec};
    void put(String k, Object? v) {
      if (v != null && v.toString().isNotEmpty) q[k] = v is List ? v.join(',') : v.toString();
    }

    switch (net) {
      case 'ws':
        final w = (ss['wsSettings'] as Map?) ?? const {};
        put('path', w['path']);
        put('host', w['host'] ?? (w['headers'] as Map?)?['Host']);
      case 'httpupgrade':
        final w = (ss['httpupgradeSettings'] as Map?) ?? const {};
        put('path', w['path']);
        put('host', w['host']);
      case 'grpc':
        final g = (ss['grpcSettings'] as Map?) ?? const {};
        put('serviceName', g['serviceName']);
        put('authority', g['authority']);
        if (g['multiMode'] == true) q['mode'] = 'multi';
      case 'xhttp' || 'splithttp':
        final x = (ss['xhttpSettings'] as Map?) ?? (ss['splithttpSettings'] as Map?) ?? const {};
        put('path', x['path']);
        put('host', x['host']);
        put('mode', x['mode']);
        if (x['extra'] is Map) q['extra'] = jsonEncode(x['extra']);
    }
    if (sec == 'tls') {
      put('sni', tls['serverName']);
      put('fp', tls['fingerprint']);
      put('alpn', tls['alpn']);
    } else if (sec == 'reality') {
      put('sni', reality['serverName']);
      put('fp', reality['fingerprint']);
      put('pbk', reality['publicKey']);
      put('sid', reality['shortId']);
      put('spx', reality['spiderX']);
    }
    return q;
  }

  String query(Map<String, String> q) =>
      q.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&');
  String hostPart(String h) => h.contains(':') ? '[$h]' : h;
  final frag = Uri.encodeComponent(name);

  switch (protocol) {
    case 'vless':
      final v =
          ((settings['vnext'] as List?) ?? const []).cast<Map>().firstOrNull ??
          (settings['address'] != null ? settings : null);
      final u =
          ((v?['users'] as List?) ?? const []).cast<Map>().firstOrNull ??
          (settings['id'] != null ? settings : null);
      if (v == null || u == null) return null;
      final q = {
        'encryption': (u['encryption'] ?? 'none').toString(),
        ...streamParams(),
      };
      if ((u['flow'] ?? '').toString().isNotEmpty) {
        q['flow'] = u['flow'].toString();
      }
      return 'vless://${u['id']}@${hostPart(v['address'].toString())}:${v['port']}?${query(q)}#$frag';
    case 'trojan':
      final s =
          ((settings['servers'] as List?) ?? const [])
              .cast<Map>()
              .firstOrNull ??
          (settings['address'] != null ? settings : null);
      if (s == null) return null;
      return 'trojan://${Uri.encodeComponent(s['password'].toString())}@${hostPart(s['address'].toString())}:${s['port']}?${query(streamParams())}#$frag';
    case 'shadowsocks':
      final s =
          ((settings['servers'] as List?) ?? const [])
              .cast<Map>()
              .firstOrNull ??
          (settings['address'] != null ? settings : null);
      if (s == null) return null;
      final cred = base64Url
          .encode(utf8.encode('${s['method']}:${s['password']}'))
          .replaceAll('=', '');
      return 'ss://$cred@${hostPart(s['address'].toString())}:${s['port']}#$frag';
    case 'vmess':
      final v =
          ((settings['vnext'] as List?) ?? const []).cast<Map>().firstOrNull ??
          (settings['address'] != null ? settings : null);
      final u =
          ((v?['users'] as List?) ?? const []).cast<Map>().firstOrNull ??
          (settings['id'] != null ? settings : null);
      if (v == null || u == null) return null;
      final p = streamParams();
      final j = {
        'v': '2',
        'ps': name,
        'add': v['address'],
        'port': '${v['port']}',
        'id': u['id'],
        'aid': '${u['alterId'] ?? 0}',
        'scy': u['security'] ?? 'auto',
        'net': net,
        'type': 'none',
        'host': p['host'] ?? '',
        'path': p['path'] ?? p['serviceName'] ?? '',
        'tls': sec == 'tls' ? 'tls' : '',
        'sni': p['sni'] ?? '',
      };
      return 'vmess://${base64.encode(utf8.encode(jsonEncode(j)))}';
  }
  return null;
}
