import 'dart:io';

/// Points the OS proxy settings at the local inbounds (macOS and Linux).
class SystemProxy {
  static bool get supported => Platform.isMacOS || Platform.isLinux;

  /// Local and private addresses excluded from the system proxy so localhost
  /// dev servers, mDNS/Bonjour and LAN hosts bypass Xray cleanly.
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

  /// Formats [defaultBypassDomains] as a GVariant string array for `gsettings`.
  static String gnomeIgnoreHostsLiteral([
    List<String> hosts = defaultBypassDomains,
  ]) => '[${hosts.map((h) => "'$h'").join(', ')}]';

  /// Shell command exporting local HTTP/HTTPS/SOCKS proxy variables for CLI tools.
  static String shellExportCommand({
    required int httpPort,
    required int socksPort,
  }) =>
      'export http_proxy=http://127.0.0.1:$httpPort '
      'https_proxy=http://127.0.0.1:$httpPort '
      'all_proxy=socks5h://127.0.0.1:$socksPort';

  // ------------------------------------------------------------------ macOS

  static Future<List<String>> _macServices() async {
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
  static Future<List<String>> _macHardwareServices() async {
    final all = await _macServices();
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

  static Future<String?> _runCommand(String exe, List<String> args) async {
    try {
      final r = await Process.run(exe, args);
      if (r.exitCode != 0) {
        final msg = '${r.stderr}${r.stdout}'.trim();
        return '$exe ${args.first}: ${msg.isEmpty ? 'exit ${r.exitCode}' : msg}';
      }
      return null;
    } on ProcessException catch (e) {
      return '$exe: ${e.message}';
    }
  }

  // ------------------------------------------------------------------ Linux

  static Future<bool> _hasBinary(String name) async {
    try {
      final r = await Process.run('which', [name]);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static bool _prefersKde() {
    final desktop =
        (Platform.environment['XDG_CURRENT_DESKTOP'] ??
                Platform.environment['DESKTOP_SESSION'] ??
                '')
            .toLowerCase();
    return desktop.contains('kde') || desktop.contains('plasma');
  }

  static Future<String?> _kdeWriteBinary() async {
    if (await _hasBinary('kwriteconfig6')) return 'kwriteconfig6';
    if (await _hasBinary('kwriteconfig5')) return 'kwriteconfig5';
    return null;
  }

  static Future<String?> _kdeReadBinary() async {
    if (await _hasBinary('kreadconfig6')) return 'kreadconfig6';
    if (await _hasBinary('kreadconfig5')) return 'kreadconfig5';
    return null;
  }

  static Future<void> _notifyKdeProxyChanged() async {
    if (!await _hasBinary('dbus-send')) return;
    try {
      await Process.run('dbus-send', [
        '--type=signal',
        '/KIO/Scheduler',
        'org.kde.KIO.Scheduler.reparseSlaveConfiguration',
        'string:',
      ]);
    } catch (_) {}
  }

  static Future<List<String>> _linuxEnable({
    required int httpPort,
    required int socksPort,
  }) async {
    final kde = _prefersKde();
    final kwrite = await _kdeWriteBinary();
    final hasGsettings = await _hasBinary('gsettings');

    if (kde && kwrite != null) {
      final errs = await _kdeEnable(kwrite, httpPort: httpPort, socksPort: socksPort);
      // Also update GNOME gsettings if installed so GTK/Electron apps follow.
      if (hasGsettings) {
        await _gnomeEnable(httpPort: httpPort, socksPort: socksPort);
      }
      return errs;
    }
    if (hasGsettings) {
      final errs = await _gnomeEnable(httpPort: httpPort, socksPort: socksPort);
      if (kwrite != null) {
        await _kdeEnable(kwrite, httpPort: httpPort, socksPort: socksPort);
      }
      return errs;
    }
    if (kwrite != null) {
      return _kdeEnable(kwrite, httpPort: httpPort, socksPort: socksPort);
    }
    return [
      'No supported desktop proxy tool (gsettings / kwriteconfig) found — use "Copy shell proxy export" for CLI apps',
    ];
  }

  static Future<List<String>> _gnomeEnable({
    required int httpPort,
    required int socksPort,
  }) async {
    final results = await Future.wait([
      _runCommand('gsettings', ['set', 'org.gnome.system.proxy', 'mode', 'manual']),
      _runCommand('gsettings', ['set', 'org.gnome.system.proxy.http', 'host', '127.0.0.1']),
      _runCommand('gsettings', ['set', 'org.gnome.system.proxy.http', 'port', '$httpPort']),
      _runCommand('gsettings', ['set', 'org.gnome.system.proxy.https', 'host', '127.0.0.1']),
      _runCommand('gsettings', ['set', 'org.gnome.system.proxy.https', 'port', '$httpPort']),
      _runCommand('gsettings', ['set', 'org.gnome.system.proxy.socks', 'host', '127.0.0.1']),
      _runCommand('gsettings', ['set', 'org.gnome.system.proxy.socks', 'port', '$socksPort']),
      _runCommand('gsettings', [
        'set',
        'org.gnome.system.proxy',
        'ignore-hosts',
        gnomeIgnoreHostsLiteral(),
      ]),
    ]);
    return results.whereType<String>().toList();
  }

  static Future<List<String>> _kdeEnable(
    String kwrite, {
    required int httpPort,
    required int socksPort,
  }) async {
    final bypass = defaultBypassDomains.join(',');
    final results = await Future.wait([
      _runCommand(kwrite, ['--file', 'kioslaverc', '--group', 'Proxy Settings', '--key', 'ProxyType', '1']),
      _runCommand(kwrite, ['--file', 'kioslaverc', '--group', 'Proxy Settings', '--key', 'httpProxy', 'http://127.0.0.1 $httpPort']),
      _runCommand(kwrite, ['--file', 'kioslaverc', '--group', 'Proxy Settings', '--key', 'httpsProxy', 'http://127.0.0.1 $httpPort']),
      _runCommand(kwrite, ['--file', 'kioslaverc', '--group', 'Proxy Settings', '--key', 'socksProxy', 'socks://127.0.0.1 $socksPort']),
      _runCommand(kwrite, ['--file', 'kioslaverc', '--group', 'Proxy Settings', '--key', 'NoProxyFor', bypass]),
    ]);
    await _notifyKdeProxyChanged();
    return results.whereType<String>().toList();
  }

  static Future<List<String>> _linuxDisable() async {
    final errors = <String>[];
    if (await _hasBinary('gsettings')) {
      final err = await _runCommand('gsettings', [
        'set',
        'org.gnome.system.proxy',
        'mode',
        'none',
      ]);
      if (err != null) errors.add(err);
    }
    final kwrite = await _kdeWriteBinary();
    if (kwrite != null) {
      final err = await _runCommand(kwrite, [
        '--file',
        'kioslaverc',
        '--group',
        'Proxy Settings',
        '--key',
        'ProxyType',
        '0',
      ]);
      if (err != null) errors.add(err);
      await _notifyKdeProxyChanged();
    }
    return errors;
  }

  static Future<bool> _linuxIsPointingAt(int httpPort) async {
    if (await _hasBinary('gsettings')) {
      try {
        final mode = await Process.run('gsettings', [
          'get',
          'org.gnome.system.proxy',
          'mode',
        ]);
        if (mode.exitCode == 0 && mode.stdout.toString().contains('manual')) {
          final host = await Process.run('gsettings', [
            'get',
            'org.gnome.system.proxy.http',
            'host',
          ]);
          final port = await Process.run('gsettings', [
            'get',
            'org.gnome.system.proxy.http',
            'port',
          ]);
          if (host.stdout.toString().contains('127.0.0.1') &&
              port.stdout.toString().trim() == '$httpPort') {
            return true;
          }
        }
      } catch (_) {}
    }
    final kread = await _kdeReadBinary();
    if (kread != null) {
      try {
        final type = await Process.run(kread, [
          '--file',
          'kioslaverc',
          '--group',
          'Proxy Settings',
          '--key',
          'ProxyType',
        ]);
        if (type.exitCode == 0 && type.stdout.toString().trim() == '1') {
          final http = await Process.run(kread, [
            '--file',
            'kioslaverc',
            '--group',
            'Proxy Settings',
            '--key',
            'httpProxy',
          ]);
          final val = http.stdout.toString();
          if (val.contains('127.0.0.1') && val.contains('$httpPort')) {
            return true;
          }
        }
      } catch (_) {}
    }
    return false;
  }

  // ------------------------------------------------------------------ public

  /// Enables HTTP, HTTPS and SOCKS proxies (plus local bypass domains) on
  /// every active hardware service / desktop environment. Returns error messages.
  static Future<List<String>> enable({
    required int httpPort,
    required int socksPort,
  }) async {
    if (Platform.isLinux) {
      return _linuxEnable(httpPort: httpPort, socksPort: socksPort);
    }
    if (!Platform.isMacOS) {
      return ['System proxy is not supported on this platform yet'];
    }
    final services = await _macHardwareServices();
    final results = await Future.wait([
      for (final s in services) ...[
        _runCommand('networksetup', ['-setwebproxy', s, '127.0.0.1', '$httpPort']),
        _runCommand('networksetup', ['-setsecurewebproxy', s, '127.0.0.1', '$httpPort']),
        _runCommand('networksetup', ['-setsocksfirewallproxy', s, '127.0.0.1', '$socksPort']),
        _runCommand('networksetup', ['-setproxybypassdomains', s, ...defaultBypassDomains]),
      ],
    ]);
    return results.whereType<String>().toList();
  }

  /// Turns the OS proxies off again.
  static Future<List<String>> disable() async {
    if (Platform.isLinux) return _linuxDisable();
    if (!Platform.isMacOS) return const [];
    final services = await _macHardwareServices();
    final results = await Future.wait([
      for (final s in services) ...[
        _runCommand('networksetup', ['-setwebproxystate', s, 'off']),
        _runCommand('networksetup', ['-setsecurewebproxystate', s, 'off']),
        _runCommand('networksetup', ['-setsocksfirewallproxystate', s, 'off']),
      ],
    ]);
    return results.whereType<String>().toList();
  }

  /// True if the OS proxy still points at our local HTTP port (e.g. after a crash).
  static Future<bool> isPointingAt(int httpPort) async {
    if (Platform.isLinux) return _linuxIsPointingAt(httpPort);
    if (!Platform.isMacOS) return false;
    final services = await _macHardwareServices();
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
