import 'dart:io';

/// Points the OS proxy settings at the local inbounds (macOS for now).
class SystemProxy {
  static bool get supported => Platform.isMacOS;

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
    final re = RegExp(r'^\(\d+\) (.+)\n\(Hardware Port: [^,]*, Device: (\S*)\)', multiLine: true);
    for (final m in re.allMatches(out)) {
      if ((m.group(2) ?? '').isNotEmpty) withDevice.add(m.group(1)!.trim());
    }
    final filtered = all.where(withDevice.contains).toList();
    return filtered.isEmpty ? all : filtered;
  }

  static Future<void> _run(List<String> args, List<String> errors) async {
    final r = await Process.run('networksetup', args);
    if (r.exitCode != 0) {
      final msg = '${r.stderr}${r.stdout}'.trim();
      errors.add('networksetup ${args.first}: ${msg.isEmpty ? 'exit ${r.exitCode}' : msg}');
    }
  }

  /// Enables HTTP, HTTPS and SOCKS proxies on every active service.
  /// Returns error messages (empty on success).
  static Future<List<String>> enable({required int httpPort, required int socksPort}) async {
    if (!supported) return ['System proxy is not supported on this platform yet'];
    final errors = <String>[];
    for (final s in await _hardwareServices()) {
      await _run(['-setwebproxy', s, '127.0.0.1', '$httpPort'], errors);
      await _run(['-setsecurewebproxy', s, '127.0.0.1', '$httpPort'], errors);
      await _run(['-setsocksfirewallproxy', s, '127.0.0.1', '$socksPort'], errors);
    }
    return errors;
  }

  /// Turns the proxies off again.
  static Future<List<String>> disable() async {
    if (!supported) return const [];
    final errors = <String>[];
    for (final s in await _hardwareServices()) {
      await _run(['-setwebproxystate', s, 'off'], errors);
      await _run(['-setsecurewebproxystate', s, 'off'], errors);
      await _run(['-setsocksfirewallproxystate', s, 'off'], errors);
    }
    return errors;
  }

  /// True if any service still points at our local HTTP port (e.g. after a crash).
  static Future<bool> isPointingAt(int httpPort) async {
    if (!supported) return false;
    for (final s in await _hardwareServices()) {
      final r = await Process.run('networksetup', ['-getwebproxy', s]);
      final out = r.stdout.toString();
      if (out.contains('Enabled: Yes') &&
          out.contains('Server: 127.0.0.1') &&
          out.contains('Port: $httpPort')) {
        return true;
      }
    }
    return false;
  }
}
