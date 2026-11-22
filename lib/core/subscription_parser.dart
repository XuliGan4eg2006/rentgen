import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/server.dart';
import 'share_link.dart';

class ParseResult {
  ParseResult(this.servers, this.skipped);
  final List<Server> servers;

  /// Human-readable reasons for entries that could not be imported.
  final List<String> skipped;
}

String _hash(String s) => sha1.convert(utf8.encode(s)).toString().substring(0, 16);

/// Parses a subscription body or pasted text: Xray JSON (one config or a
/// list), plain share links, or base64-encoded share links.
ParseResult parseProfiles(String body, {String? subscriptionId}) {
  final text = body.trim().replaceFirst('﻿', '');
  final scope = subscriptionId ?? 'manual';

  if (text.startsWith('[') || text.startsWith('{')) {
    final decoded = jsonDecode(text);
    final list = decoded is List ? decoded : [decoded];
    final servers = <Server>[];
    final skipped = <String>[];
    final seen = <String, int>{};
    for (final (i, c) in list.indexed) {
      if (c is! Map || c['outbounds'] is! List) {
        skipped.add('Entry ${i + 1}: not an Xray config');
        continue;
      }
      final config = c.cast<String, dynamic>();
      final name = (config['remarks'] as String?)?.trim().isNotEmpty == true
          ? config['remarks'] as String
          : 'Config ${i + 1}';
      final n = seen[name] = (seen[name] ?? 0) + 1;
      final server = Server(
        id: _hash('$scope|json|$name|$n'),
        name: name,
        kind: ServerKind.json,
        config: config,
        subscriptionId: subscriptionId,
      );
      if (server.proxyOutbounds.isEmpty) {
        skipped.add('$name: no proxy outbounds');
        continue;
      }
      servers.add(server);
    }
    return ParseResult(servers, skipped);
  }

  var lines = text.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  if (!lines.any(looksLikeShareLink)) {
    final decoded = tryDecodeBase64(text);
    if (decoded != null) {
      lines = decoded.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    }
  }

  final parsed = <ParsedLink>[];
  final skipped = <String>[];
  for (final l in lines) {
    if (!looksLikeShareLink(l)) continue;
    try {
      parsed.add(parseShareLink(l));
    } on ShareLinkException catch (e) {
      skipped.add(e.message);
    } catch (e) {
      skipped.add('Could not parse a link: $e');
    }
  }

  // Number repeated names so every entry is distinguishable.
  final totals = <String, int>{};
  for (final p in parsed) {
    totals[p.name] = (totals[p.name] ?? 0) + 1;
  }
  final seen = <String, int>{};
  final servers = [
    for (final p in parsed)
      () {
        final n = seen[p.name] = (seen[p.name] ?? 0) + 1;
        final name = totals[p.name]! > 1 ? '${p.name} #$n' : p.name;
        return Server(
          id: _hash('$scope|link|${p.name}|$n'),
          name: name,
          kind: ServerKind.link,
          config: p.outbound,
          subscriptionId: subscriptionId,
          raw: p.raw,
        );
      }(),
  ];
  return ParseResult(servers, skipped);
}

/// Metadata from subscription response headers.
class SubscriptionMeta {
  String? title;
  int? updateIntervalHours;
  int? upload, download, total;
  DateTime? expire;
}

SubscriptionMeta parseSubscriptionHeaders(String? Function(String) header) {
  final meta = SubscriptionMeta();
  final title = header('profile-title');
  if (title != null && title.isNotEmpty) {
    if (title.startsWith('base64:')) {
      try {
        meta.title = utf8.decode(base64.decode(title.substring(7)));
      } catch (_) {}
    } else {
      meta.title = title;
    }
  }
  meta.updateIntervalHours = int.tryParse(header('profile-update-interval') ?? '');
  final info = header('subscription-userinfo');
  if (info != null) {
    for (final part in info.split(';')) {
      final kv = part.split('=');
      if (kv.length != 2) continue;
      final v = int.tryParse(kv[1].trim());
      switch (kv[0].trim()) {
        case 'upload':
          meta.upload = v;
        case 'download':
          meta.download = v;
        case 'total':
          meta.total = v;
        case 'expire':
          if (v != null && v > 0) meta.expire = DateTime.fromMillisecondsSinceEpoch(v * 1000);
      }
    }
  }
  return meta;
}
