import 'dart:io';

/// Points the OS proxy settings at the local inbounds (macOS for now).
class SystemProxy {
  static bool get supported => Platform.isMacOS;

  /// Local and private addresses excluded from the macOS system proxy so
  /// localhost dev servers, Bonjour/AirDrop and LAN hosts bypass Xray cleanly.
  static const defaultBypassDomains = [
    'localhost',
    '127.0.0.1',
    '::1',
    '*.local',
    '169.254.0.0/16',
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
  ];

  /// Shell command exporting local HTTP/HTTPS/SOCKS proxy variables for CLI tools.
  static String shellExportCommand({
    required int httpPort,
    required int socksPort,
  }) =>
      'export http_proxy=http://127.0.0.1:$httpPort '
      'https_proxy=http://127.0.0.1:$httpPort '
      'all_proxy=socks5h://127.0.0.1:$socksPort';

  static Future<List<String>> _services() async {
    final r = await Process.run('networksetup', ['-listallnetworkservices']);
    if (r.exitCode != 0) return const [];
    return r.stdout
        .toString()
        .split('\n')
        .skip(1) // "An asterisk (*) denotes…"
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('*'))
        .toList();
  }

  /// Services backed by a hardware port (Wi-Fi, Ethernet…), not VPN entries.
  static Future<List<String>> _hardwareServices() async {
    final all = await _services();
    final r = await Process.run('networksetup', ['-listnetworkserviceorder']);
    if (r.exitCode != 0) return all;
    final out = r.stdout.toString();
    final withDevice = <String>{};
    final re = RegExp(
      r'^\(\d+\) (.+)\n\(Hardware Port: [^,]*, Device: (\S*)\)',
      multiLine: true,
    );
    for (final m in re.allMatches(out)) {
      if ((m.group(2) ?? '').isNotEmpty) withDevice.add(m.group(1)!.trim());
    }
    final filtered = all.where(withDevice.contains).toList();
    return filtered.isEmpty ? all : filtered;
  }

  static Future<String?> _run(List<String> args) async {
    final r = await Process.run('networksetup', args);
    if (r.exitCode != 0) {
      final msg = '${r.stderr}${r.stdout}'.trim();
      return 'networksetup ${args.first}: ${msg.isEmpty ? 'exit ${r.exitCode}' : msg}';
    }
    return null;
  }

  /// Enables HTTP, HTTPS and SOCKS proxies (plus local bypass domains) on
  /// every active hardware service in parallel. Returns error messages.
  static Future<List<String>> enable({
    required int httpPort,
    required int socksPort,
  }) async {
    if (!supported) {
      return ['System proxy is not supported on this platform yet'];
    }
    final services = await _hardwareServices();
    final results = await Future.wait([
      for (final s in services) ...[
        _run(['-setwebproxy', s, '127.0.0.1', '$httpPort']),
        _run(['-setsecurewebproxy', s, '127.0.0.1', '$httpPort']),
        _run(['-setsocksfirewallproxy', s, '127.0.0.1', '$socksPort']),
        _run(['-setproxybypassdomains', s, ...defaultBypassDomains]),
      ],
    ]);
    return results.whereType<String>().toList();
  }

  /// Turns the proxies off again in parallel.
  static Future<List<String>> disable() async {
    if (!supported) return const [];
    final services = await _hardwareServices();
    final results = await Future.wait([
      for (final s in services) ...[
        _run(['-setwebproxystate', s, 'off']),
        _run(['-setsecurewebproxystate', s, 'off']),
        _run(['-setsocksfirewallproxystate', s, 'off']),
      ],
    ]);
    return results.whereType<String>().toList();
  }

  /// True if any service still points at our local HTTP port (e.g. after a crash).
  static Future<bool> isPointingAt(int httpPort) async {
    if (!supported) return false;
    final services = await _hardwareServices();
    final checks = await Future.wait([
      for (final s in services)
        Process.run('networksetup', ['-getwebproxy', s]).then((r) {
          final out = r.stdout.toString();
          return out.contains('Enabled: Yes') &&
              out.contains('Server: 127.0.0.1') &&
              out.contains('Port: $httpPort');
        }),
    ]);
    return checks.any((v) => v);
  }
}
