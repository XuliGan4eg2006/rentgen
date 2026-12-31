import 'dart:convert';

/// Health/probe phase of Xray-core's internal observatory / balancer subsystem.
enum CoreProbeState {
  /// No observatory configured (plain outbound or non-probing balancer).
  none('Running'),

  /// Observatory is actively probing nodes (or awaiting first probe results).
  probing('Probing'),

  /// Observatory has healthy nodes available.
  ready('Ready'),

  /// Active traffic is on a fallback or some probes are failing.
  degraded('Fallback'),

  /// All observed nodes are unreachable.
  error('All down');

  const CoreProbeState(this.label);
  final String label;
}

/// Sentinel delay Xray-core uses for failed probes (in ms).
const int _kXrayFailedDelayMs = 99999999;

/// Health & latency reported by Xray's `observatory` or `burstObservatory`.
class OutboundObservation {
  const OutboundObservation({
    required this.tag,
    required this.alive,
    this.delayMs,
    this.lastTryAt,
    this.lastSeenAt,
    this.lastError = '',
  });

  final String tag;
  final bool alive;

  /// Round-trip delay in milliseconds, or null when dead/unmeasured.
  final int? delayMs;
  final DateTime? lastTryAt;
  final DateTime? lastSeenAt;
  final String lastError;
}

/// Live and cumulative traffic for a single Xray outbound tag.
class OutboundTraffic {
  const OutboundTraffic({
    required this.tag,
    this.downBps = 0,
    this.upBps = 0,
    this.totalDown = 0,
    this.totalUp = 0,
  });

  final String tag;
  final double downBps;
  final double upBps;
  final int totalDown;
  final int totalUp;

  double get totalBps => downBps + upBps;
  int get totalBytes => totalDown + totalUp;
}

/// Configured balancer metadata combined with live `RoutingService` state.
class BalancerInfo {
  const BalancerInfo({
    required this.tag,
    required this.strategy,
    this.selectors = const [],
    this.fallbackTag,
    this.chosenTargets = const [],
    this.overrideTarget,
  });

  final String tag;
  final String strategy;
  final List<String> selectors;
  final String? fallbackTag;

  /// Outbound tag(s) currently selected by Xray's balancer strategy
  /// (`principle_target` from `RoutingService.GetBalancerInfo`).
  final List<String> chosenTargets;

  /// Manual override pinned via `RoutingService.OverrideBalancerTarget`.
  final String? overrideTarget;

  BalancerInfo copyWith({
    List<String>? chosenTargets,
    String? overrideTarget,
    bool clearOverride = false,
  }) => BalancerInfo(
    tag: tag,
    strategy: strategy,
    selectors: selectors,
    fallbackTag: fallbackTag,
    chosenTargets: chosenTargets ?? this.chosenTargets,
    overrideTarget: clearOverride
        ? null
        : (overrideTarget ?? this.overrideTarget),
  );

  bool matchesOutbound(String outboundTag) {
    for (final prefix in selectors) {
      if (prefix.isEmpty || outboundTag.startsWith(prefix)) return true;
    }
    return false;
  }
}

/// A recent routing decision parsed from Xray's access log.
class CoreRouteEvent {
  const CoreRouteEvent({
    required this.time,
    required this.destination,
    required this.inbound,
    required this.outbound,
    this.protocol = 'tcp',
  });

  final DateTime time;
  final String destination;
  final String inbound;
  final String outbound;
  final String protocol;
}

/// Recorded when Xray-core switches its active proxy outbound (e.g. balancer
/// failover, leastLoad pick, or manual pin).
class CoreSwitchEvent {
  const CoreSwitchEvent({
    required this.time,
    required this.to,
    this.from,
    this.delayMs,
    this.reason = 'auto',
  });

  final DateTime time;
  final String? from;
  final String to;
  final int? delayMs;

  /// `'auto'`, `'fallback'`, or `'pinned'`.
  final String reason;
}

/// A DNS resolution parsed from Xray's DNS log lines.
class CoreDnsEvent {
  const CoreDnsEvent({
    required this.time,
    required this.server,
    required this.domain,
    required this.answers,
    this.recordType,
    this.rttMs,
  });

  final DateTime time;
  final String server;
  final String domain;
  final List<String> answers;
  final String? recordType;
  final int? rttMs;
}

/// A recent warning, error, or rejected connection from Xray-core.
class CoreErrorEvent {
  const CoreErrorEvent({
    required this.time,
    required this.module,
    required this.message,
    this.isError = false,
  });

  final DateTime time;
  final String module;
  final String message;
  final bool isError;
}

/// Static structure extracted from the running Xray JSON config.
class CoreConfigMeta {
  const CoreConfigMeta({
    this.balancers = const [],
    this.hasObservatory = false,
    this.observatoryKind,
    this.probeUrl,
    this.probeInterval,
    this.subjectSelectors = const [],
    this.expectedObservedTags = const [],
    this.proxyTags = const [],
    this.nonProxyTags = const {},
    this.loopbackTags = const {},
    this.outboundEndpoints = const {},
  });

  final List<BalancerInfo> balancers;
  final bool hasObservatory;

  /// `'observatory'` or `'burstObservatory'`, or null when neither is present.
  final String? observatoryKind;
  final String? probeUrl;
  final Duration? probeInterval;
  final List<String> subjectSelectors;
  final List<String> expectedObservedTags;
  final List<String> proxyTags;
  final Set<String> nonProxyTags;
  final Set<String> loopbackTags;
  final Map<String, String> outboundEndpoints;

  bool get hasBalancers => balancers.isNotEmpty;

  static const _nonProxyProtocols = {
    'freedom',
    'blackhole',
    'dns',
    'loopback',
  };

  factory CoreConfigMeta.fromConfig(Map<String, dynamic> config) {
    final proxyTags = <String>[];
    final nonProxyTags = <String>{'direct', 'block', 'api', 'metrics'};
    final loopbackTags = <String>{};
    final endpoints = <String, String>{};
    final allOutboundTags = <String>[];

    final rawOutbounds = (config['outbounds'] as List?) ?? const [];
    for (final raw in rawOutbounds) {
      if (raw is! Map) continue;
      final tag = raw['tag']?.toString() ?? '';
      final proto = raw['protocol']?.toString() ?? '';
      if (tag.isNotEmpty) allOutboundTags.add(tag);
      if (proto == 'loopback' && tag.isNotEmpty) {
        loopbackTags.add(tag);
      }
      if (_nonProxyProtocols.contains(proto)) {
        if (tag.isNotEmpty) nonProxyTags.add(tag);
      } else if (tag.isNotEmpty) {
        proxyTags.add(tag);
        final ep = _extractEndpoint(raw);
        if (ep != null) endpoints[tag] = ep;
      }
    }

    final routing = config['routing'] as Map?;
    final rawBalancers = (routing?['balancers'] as List?) ?? const [];
    final balancers = <BalancerInfo>[];
    for (final raw in rawBalancers) {
      if (raw is! Map) continue;
      final tag = raw['tag']?.toString() ?? '';
      if (tag.isEmpty) continue;
      final strategy =
          ((raw['strategy'] as Map?)?['type'] ?? 'random').toString();
      final selectors = [
        for (final s in (raw['selector'] as List?) ?? const []) s.toString(),
      ];
      final fallback = raw['fallbackTag']?.toString();
      balancers.add(
        BalancerInfo(
          tag: tag,
          strategy: strategy,
          selectors: selectors,
          fallbackTag: fallback != null && fallback.isNotEmpty
              ? fallback
              : null,
        ),
      );
    }

    final obs = config['observatory'] as Map?;
    final burst = config['burstObservatory'] as Map?;
    final hasObservatory = obs != null || burst != null;
    final kind = obs != null
        ? 'observatory'
        : burst != null
        ? 'burstObservatory'
        : null;

    final subjectSelectors = <String>[];
    String? probeUrl;
    Duration? probeInterval;
    if (obs != null) {
      for (final s in (obs['subjectSelector'] as List?) ?? const []) {
        subjectSelectors.add(s.toString());
      }
      probeUrl = (obs['probeUrl'] ?? obs['probeURL'])?.toString();
      probeInterval = parseGoDuration(obs['probeInterval']?.toString());
    } else if (burst != null) {
      for (final s in (burst['subjectSelector'] as List?) ?? const []) {
        subjectSelectors.add(s.toString());
      }
      final pingCfg = burst['pingConfig'] as Map?;
      probeUrl = pingCfg?['destination']?.toString();
      probeInterval = parseGoDuration(pingCfg?['interval']?.toString());
    }

    final expected = <String>[];
    if (hasObservatory) {
      for (final tag in allOutboundTags) {
        if (nonProxyTags.contains(tag)) continue;
        if (subjectSelectors.isEmpty ||
            subjectSelectors.any((p) => p.isEmpty || tag.startsWith(p))) {
          expected.add(tag);
        }
      }
    }

    return CoreConfigMeta(
      balancers: balancers,
      hasObservatory: hasObservatory,
      observatoryKind: kind,
      probeUrl: probeUrl,
      probeInterval: probeInterval,
      subjectSelectors: subjectSelectors,
      expectedObservedTags: expected,
      proxyTags: proxyTags,
      nonProxyTags: nonProxyTags,
      loopbackTags: loopbackTags,
      outboundEndpoints: endpoints,
    );
  }

  static String? _extractEndpoint(Map outbound) {
    final s = (outbound['settings'] as Map?) ?? const {};
    final list = (s['vnext'] ?? s['servers']) as List?;
    final first = list != null && list.isNotEmpty
        ? list.first as Map
        : (s['address'] != null ? s : null);
    if (first == null) return null;
    final addr = first['address']?.toString();
    final port = first['port']?.toString();
    if (addr == null || addr.isEmpty) return null;
    return port != null && port.isNotEmpty ? '$addr:$port' : addr;
  }
}

/// Real-time transparency snapshot of what Xray-core is doing right now.
class CoreActivity {
  const CoreActivity({
    this.running = false,
    this.meta = const CoreConfigMeta(),
    this.probeState = CoreProbeState.none,
    this.balancers = const [],
    this.observations = const {},
    this.outboundTraffic = const {},
    this.activeOutbound,
    this.activeOutboundFromTraffic = false,
    this.usingFallback = false,
    this.probingTag,
    this.lastProbeAt,
    this.lastProbeError = '',
    this.proxyConns = 0,
    this.directConns = 0,
    this.blockConns = 0,
    this.rejectedConns = 0,
    this.memAllocBytes,
    this.recentRoutes = const [],
    this.recentDns = const [],
    this.recentErrors = const [],
    this.switchHistory = const [],
    this.statusNote = '',
  });

  static const idle = CoreActivity();

  final bool running;
  final CoreConfigMeta meta;
  final CoreProbeState probeState;
  final List<BalancerInfo> balancers;
  final Map<String, OutboundObservation> observations;
  final Map<String, OutboundTraffic> outboundTraffic;

  /// Best-known currently chosen/active proxy outbound tag.
  final String? activeOutbound;

  /// True when [activeOutbound] was confirmed by live traffic or access logs.
  final bool activeOutboundFromTraffic;

  /// True when traffic or balancer selection is currently on a fallback tag.
  final bool usingFallback;

  /// Tag currently being probed, when reported by observatory logs.
  final String? probingTag;

  /// Timestamp of the latest completed/attempted observatory probe.
  final DateTime? lastProbeAt;
  final String lastProbeError;

  final int proxyConns;
  final int directConns;
  final int blockConns;
  final int rejectedConns;

  /// Live Go heap memory (`memstats.Alloc`) reported by `/debug/vars`.
  final int? memAllocBytes;

  final List<CoreRouteEvent> recentRoutes;
  final List<CoreDnsEvent> recentDns;
  final List<CoreErrorEvent> recentErrors;
  final List<CoreSwitchEvent> switchHistory;

  /// Concise 1-line summary of what Xray is currently doing.
  final String statusNote;

  bool get hasBalancers => balancers.isNotEmpty || meta.hasBalancers;
  bool get hasObservatory => meta.hasObservatory || observations.isNotEmpty;

  int get proxyTotalBytes {
    var total = 0;
    for (final entry in outboundTraffic.entries) {
      if (!meta.nonProxyTags.contains(entry.key)) {
        total += entry.value.totalBytes;
      }
    }
    return total;
  }

  int get directTotalBytes {
    var total = 0;
    for (final entry in outboundTraffic.entries) {
      if (entry.key == 'direct' || entry.key.contains('direct')) {
        total += entry.value.totalBytes;
      }
    }
    return total;
  }

  double get proxyBps {
    var total = 0.0;
    for (final entry in outboundTraffic.entries) {
      if (!meta.nonProxyTags.contains(entry.key)) {
        total += entry.value.totalBps;
      }
    }
    return total;
  }

  double get directBps {
    var total = 0.0;
    for (final entry in outboundTraffic.entries) {
      if (entry.key == 'direct' || entry.key.contains('direct')) {
        total += entry.value.totalBps;
      }
    }
    return total;
  }

  static String formatBytes(int bytes) {
    if (bytes >= 1 << 30) {
      return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1 << 20) {
      return '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1 << 10) {
      return '${(bytes / (1 << 10)).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  int get totalNodeCount {
    if (meta.expectedObservedTags.isNotEmpty) {
      return meta.expectedObservedTags.length;
    }
    if (observations.isNotEmpty) return observations.length;
    return meta.proxyTags.length;
  }

  int get observedCount => observations.length;

  int get aliveCount => observations.values.where((o) => o.alive).length;

  OutboundObservation? get activeObservation =>
      activeOutbound == null ? null : observations[activeOutbound!];

  int? get activeDelayMs {
    final obs = activeObservation;
    if (obs != null && obs.alive) return obs.delayMs;
    return null;
  }

  int? get fastestDelayMs {
    int? best;
    for (final o in observations.values) {
      if (!o.alive || o.delayMs == null) continue;
      if (best == null || o.delayMs! < best) best = o.delayMs;
    }
    return best;
  }

  CoreRouteEvent? get lastRoute =>
      recentRoutes.isEmpty ? null : recentRoutes.first;

  bool get hasManualOverride =>
      balancers.any((b) => b.overrideTarget != null && b.overrideTarget!.isNotEmpty);

  /// Countdown to the next observatory health check, when `probeInterval` is known.
  String? nextProbeLabel(DateTime now) {
    if (!hasObservatory) return null;
    if (probeState == CoreProbeState.probing) return 'checking…';
    final interval = meta.probeInterval;
    if (interval == null || interval <= Duration.zero) return null;
    final last = lastProbeAt;
    if (last == null) return 'pending';
    final next = last.add(interval);
    final diff = next.difference(now);
    final seconds = diff.isNegative ? 0 : diff.inSeconds;
    if (seconds == 0) return 'due';
    if (seconds < 60) return 'in ${seconds}s';
    final mins = seconds ~/ 60;
    final rem = seconds % 60;
    if (mins < 60) {
      return rem == 0 ? 'in ${mins}m' : 'in ${mins}m ${rem.toString().padLeft(2, '0')}s';
    }
    final hours = mins ~/ 60;
    final remMin = mins % 60;
    return 'in ${hours}h ${remMin}m';
  }

  /// Shortens long random-hex outbound tags for tight UI spaces while keeping
  /// human-readable prefixes (e.g. `NL+-RU-BS-5-1810baea6351` -> `NL+-RU-BS-5`,
  /// `bs-2269fc4e85b14c2180898eebf1d4481d` -> `bs-2269fc`).
  static String compactTag(String tag) {
    final trailingHex = RegExp(r'^(.+?)-([0-9a-fA-F]{10,})$').firstMatch(tag);
    if (trailingHex != null) {
      final prefix = trailingHex.group(1)!;
      final hex = trailingHex.group(2)!;
      // Keep short hash when prefix is generic like "bs".
      if (prefix.length <= 4) return '$prefix-${hex.substring(0, 6)}';
      return prefix;
    }
    return tag;
  }
}

/// Parses a Go-style duration string like `30m`, `10s`, `2500ms`, `1h30m`, `1m30s`.
Duration? parseGoDuration(String? raw) {
  if (raw == null) return null;
  final text = raw.trim();
  if (text.isEmpty) return null;
  final matches = RegExp(r'(\d+(?:\.\d+)?)(ns|us|µs|ms|s|m|h)').allMatches(text);
  if (matches.isEmpty) return null;
  var totalMicros = 0.0;
  var consumed = 0;
  for (final m in matches) {
    if (m.start != consumed) return null;
    consumed = m.end;
    final value = double.tryParse(m.group(1)!);
    if (value == null) return null;
    final unit = m.group(2)!;
    totalMicros += switch (unit) {
      'ns' => value / 1000,
      'us' || 'µs' => value,
      'ms' => value * 1000,
      's' => value * 1000 * 1000,
      'm' => value * 60 * 1000 * 1000,
      'h' => value * 3600 * 1000 * 1000,
      _ => 0,
    };
  }
  if (consumed != text.length) return null;
  return Duration(microseconds: totalMicros.round());
}

DateTime? _parseUnixTimestamp(Object? value) {
  final num? n = value is num
      ? value
      : (value is String ? num.tryParse(value) : null);
  if (n == null || n <= 0) return null;
  final raw = n.toInt();
  // Seconds (< 1e12) vs milliseconds (>= 1e12).
  final ms = raw >= 1000000000000 ? raw : raw * 1000;
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

int? _parseDelayMs(Object? value, {required bool alive}) {
  if (!alive) return null;
  final num? n = value is num
      ? value
      : (value is String ? num.tryParse(value) : null);
  if (n == null) return null;
  final ms = n.round();
  if (ms <= 0 || ms >= _kXrayFailedDelayMs) return null;
  return ms;
}

/// Parses the `observatory` section of Xray's `/debug/vars` JSON payload.
Map<String, OutboundObservation> parseDebugVarsObservatory(
  Map<String, dynamic> vars,
) {
  final raw = vars['observatory'];
  if (raw == null) return const {};

  final result = <String, OutboundObservation>{};

  void addItem(String fallbackKey, Object? item) {
    if (item is! Map) return;
    final tag =
        (item['outbound_tag'] ?? item['outboundTag'] ?? fallbackKey)
            ?.toString() ??
        '';
    if (tag.isEmpty) return;
    final alive = item['alive'] == true;
    final delayMs = _parseDelayMs(item['delay'], alive: alive);
    final lastTry = _parseUnixTimestamp(
      item['last_try_time'] ?? item['lastTryTime'],
    );
    final lastSeen = _parseUnixTimestamp(
      item['last_seen_time'] ?? item['lastSeenTime'],
    );
    final lastError =
        (item['last_error_reason'] ?? item['lastErrorReason'] ?? '')
            .toString()
            .trim();
    result[tag] = OutboundObservation(
      tag: tag,
      alive: alive,
      delayMs: delayMs,
      lastTryAt: lastTry,
      lastSeenAt: lastSeen,
      lastError: lastError,
    );
  }

  if (raw is Map) {
    final statusList = raw['status'];
    if (statusList is List) {
      for (final item in statusList) {
        addItem('', item);
      }
    } else {
      for (final entry in raw.entries) {
        addItem(entry.key.toString(), entry.value);
      }
    }
  } else if (raw is List) {
    for (final item in raw) {
      addItem('', item);
    }
  }

  return result;
}

/// Extracts Xray's live Go heap memory (`memstats.Alloc`) from `/debug/vars`.
int? parseDebugVarsMemAlloc(Map<String, dynamic> vars) {
  final mem = vars['memstats'];
  if (mem is! Map) return null;
  final alloc = mem['Alloc'] ?? mem['alloc'];
  return alloc is num && alloc >= 0 ? alloc.toInt() : null;
}

final _dnsAnswerRe = RegExp(
  r'^(\S+)\s+got answer:\s+(\S+?)\.?\s+(?:(Type\w+)\s+)?->\s*\[([^\]]*)\](?:.*?(?:rtt:\s*| )(\d+(?:\.\d+)?(?:ns|us|µs|ms|s)))?',
);

/// Parses a DNS resolution log line such as:
/// - `UDP:8.8.8.8:53 got answer: google.com. -> [142.250.74.46] 24ms`
/// - `TCPL//127.0.0.1:25353 got answer: example.test. TypeA -> [127.0.0.1], rtt: 9.6ms`
CoreDnsEvent? parseDnsLogLine(String msg, DateTime time) {
  final m = _dnsAnswerRe.firstMatch(msg.trim());
  if (m == null) return null;
  final server = m.group(1)!;
  final domain = m.group(2)!;
  final recordType = m.group(3);
  final rawAnswers = m.group(4)!.trim();
  final answers = rawAnswers.isEmpty
      ? const <String>[]
      : rawAnswers
            .split(RegExp(r'[\s,]+'))
            .where((s) => s.isNotEmpty)
            .toList();
  final rawRtt = m.group(5);
  final dur = parseGoDuration(rawRtt);
  final rttMs = dur == null ? null : (dur.inMicroseconds / 1000).round();
  return CoreDnsEvent(
    time: time,
    server: server,
    domain: domain,
    answers: answers,
    recordType: recordType,
    rttMs: rttMs,
  );
}

/// Parses JSON printed by `xray api bi --server=... <balancerTag>`.
({List<String> targets, String? overrideTarget})? parseBalancerInfoJson(
  String text,
) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final start = trimmed.indexOf('{');
  if (start < 0) return null;
  try {
    final decoded = jsonDecode(trimmed.substring(start));
    if (decoded is! Map) return null;
    final balancer = (decoded['balancer'] as Map?) ?? decoded;
    final pt =
        (balancer['principle_target'] ?? balancer['principleTarget']) as Map?;
    final rawTags = pt?['tag'];
    final targets = <String>[];
    if (rawTags is List) {
      for (final t in rawTags) {
        final s = t?.toString() ?? '';
        if (s.isNotEmpty) targets.add(s);
      }
    } else if (rawTags is String && rawTags.isNotEmpty) {
      targets.add(rawTags);
    }
    final override = balancer['override'] as Map?;
    final overrideTag = override?['target']?.toString();
    return (
      targets: targets,
      overrideTarget: overrideTag != null && overrideTag.isNotEmpty
          ? overrideTag
          : null,
    );
  } catch (_) {
    return null;
  }
}

/// Outcome of evaluating a domain or IP against Xray's `routing.rules`.
class RouteTestResult {
  const RouteTestResult({
    required this.target,
    required this.outbound,
    this.balancerTag,
    this.resolvedNode,
    this.ruleLabel = 'default',
    this.note,
  });

  final String target;
  final String outbound;
  final String? balancerTag;
  final String? resolvedNode;
  final String ruleLabel;
  final String? note;
}

int? _parseIpv4(String s) {
  final parts = s.split('.');
  if (parts.length != 4) return null;
  var value = 0;
  for (final p in parts) {
    final octet = int.tryParse(p);
    if (octet == null || octet < 0 || octet > 255) return null;
    value = (value << 8) | octet;
  }
  return value;
}

bool _matchesIpPattern(String target, String pattern) {
  final p = pattern.trim();
  if (p.isEmpty || p.startsWith('geoip:')) return false;
  if (p == target) return true;
  final slash = p.indexOf('/');
  if (slash > 0) {
    final targetV4 = _parseIpv4(target);
    final netV4 = _parseIpv4(p.substring(0, slash));
    final prefix = int.tryParse(p.substring(slash + 1));
    if (targetV4 != null &&
        netV4 != null &&
        prefix != null &&
        prefix >= 0 &&
        prefix <= 32) {
      final mask = prefix == 0 ? 0 : (0xffffffff << (32 - prefix)) & 0xffffffff;
      return (targetV4 & mask) == (netV4 & mask);
    }
  }
  return false;
}

bool _matchesDomainPattern(String host, String pattern) {
  final p = pattern.trim().toLowerCase();
  if (p.isEmpty || p.startsWith('geosite:')) return false;
  if (p.startsWith('full:')) return host == p.substring(5);
  if (p.startsWith('domain:')) {
    final dom = p.substring(7);
    return host == dom || host.endsWith('.$dom');
  }
  if (p.startsWith('keyword:')) return host.contains(p.substring(8));
  if (p.startsWith('regexp:')) {
    try {
      return RegExp(p.substring(7), caseSensitive: false).hasMatch(host);
    } catch (_) {
      return false;
    }
  }
  return host.contains(p);
}

/// Evaluates how [rawTarget] (domain, URL, or IPv4/IPv6) routes through
/// [config]'s `routing.rules`, resolving any matched balancer to its active
/// node from [activity] when available.
RouteTestResult evaluateRoute(
  Map<String, dynamic> config,
  String rawTarget, {
  CoreActivity? activity,
}) {
  var target = rawTarget.trim().toLowerCase();
  if (target.contains('://')) {
    target = Uri.tryParse(target)?.host.toLowerCase() ?? target;
  }
  target = target.replaceFirst(RegExp(r'/.*$'), '');
  if (!target.startsWith('[')) {
    target = target.replaceFirst(RegExp(r':\d+$'), '');
  }

  final isIp = _parseIpv4(target) != null || target.contains(':');
  final routing = config['routing'] as Map?;
  final rules = ((routing?['rules'] as List?) ?? const []).whereType<Map>();
  final skippedGeo = <String>[];

  RouteTestResult finish(
    String? outboundTag,
    String? balancerTag,
    String ruleLabel,
  ) {
    String? resolved;
    if (balancerTag != null && balancerTag.isNotEmpty && activity != null) {
      for (final b in activity.balancers) {
        if (b.tag == balancerTag) {
          resolved =
              b.overrideTarget ??
              (b.chosenTargets.isNotEmpty ? b.chosenTargets.first : null);
          break;
        }
      }
      resolved ??= activity.activeOutbound;
    }
    return RouteTestResult(
      target: target,
      outbound: outboundTag ?? balancerTag ?? 'proxy',
      balancerTag: balancerTag,
      resolvedNode: resolved,
      ruleLabel: ruleLabel,
      note: skippedGeo.isEmpty
          ? null
          : 'Note: ${skippedGeo.take(2).join(', ')} require Xray geo database at runtime',
    );
  }

  var idx = 0;
  for (final rule in rules) {
    idx++;
    // Skip rules bound strictly to internal inbounds (dns-in, lo-in-*, api).
    final inbounds = (rule['inboundTag'] as List?)
        ?.map((e) => e.toString())
        .toList();
    if (inbounds != null &&
        inbounds.isNotEmpty &&
        !inbounds.contains('socks') &&
        !inbounds.contains('http') &&
        !inbounds.contains('tun')) {
      continue;
    }
    final domains = (rule['domain'] as List?)
        ?.map((e) => e.toString())
        .toList();
    final ips = (rule['ip'] as List?)?.map((e) => e.toString()).toList();
    final outTag = rule['outboundTag']?.toString();
    final balTag = rule['balancerTag']?.toString();
    final label = (rule['ruleTag']?.toString().isNotEmpty == true)
        ? rule['ruleTag'].toString()
        : 'rule #$idx';

    if (domains != null && domains.isNotEmpty) {
      for (final d in domains) {
        if (d.startsWith('geosite:')) skippedGeo.add(d);
      }
      if (!isIp && domains.any((d) => _matchesDomainPattern(target, d))) {
        return finish(outTag, balTag, label);
      }
      continue;
    }
    if (ips != null && ips.isNotEmpty) {
      for (final ip in ips) {
        if (ip.startsWith('geoip:')) skippedGeo.add(ip);
      }
      if (isIp && ips.any((p) => _matchesIpPattern(target, p))) {
        return finish(outTag, balTag, label);
      }
      continue;
    }
    // Catch-all rule (e.g. `network: tcp,udp`).
    if (rule['network'] != null || rule['port'] != null) {
      return finish(outTag, balTag, label);
    }
  }

  final outbounds = ((config['outbounds'] as List?) ?? const [])
      .whereType<Map>()
      .toList();
  final firstTag = outbounds.isNotEmpty
      ? (outbounds.first['tag']?.toString() ?? 'proxy')
      : 'proxy';
  return finish(firstTag, null, 'default (first outbound)');
}
