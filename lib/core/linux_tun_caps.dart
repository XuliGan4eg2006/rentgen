import 'dart:io';

/// Outcome of attempting to grant Linux TUN capabilities (`setcap` +
/// `rp_filter=2` via `pkexec`).
enum LinuxCapsOutcome { granted, cancelled, failed }

class LinuxCapsResult {
  const LinuxCapsResult(this.outcome, {this.message});
  final LinuxCapsOutcome outcome;
  final String? message;

  bool get ok => outcome == LinuxCapsOutcome.granted;
}

typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Checks and configures Linux prerequisites for rootless TUN mode:
/// 1. File capabilities (`CAP_NET_ADMIN`, `CAP_NET_RAW`, `CAP_NET_BIND_SERVICE`)
///    on the `xray` binary so it can create `rentgen0`, configure IP/routes, and
///    bind outbound sockets via `SO_BINDTODEVICE`.
/// 2. Loose reverse-path filtering (`rp_filter = 2`) when strict mode (`1`) is
///    active (the Ubuntu default), so return packets on the physical NIC are
///    not dropped as martian packets while TUN split-default routes are active.
///
/// Uses a single `pkexec` invocation to display the desktop password prompt.
abstract final class LinuxTunCaps {
  static const requiredCapSpec =
      'cap_net_admin,cap_net_raw,cap_net_bind_service+ep';

  static const _setupScript = r'''
"$1" "$2" "$3" || exit $?
for f in /proc/sys/net/ipv4/conf/*/rp_filter; do
  case "$f" in */lo/rp_filter) continue ;; esac
  if [ -w "$f" ] && [ "$(cat "$f" 2>/dev/null)" = "1" ]; then
    echo 2 > "$f" || true
  fi
done
if [ -d /etc/sysctl.d ]; then
  printf 'net.ipv4.conf.all.rp_filter=2\nnet.ipv4.conf.default.rp_filter=2\n' > /etc/sysctl.d/99-rentgen-tun.conf || true
fi
''';

  static Future<ProcessResult> _defaultRun(String exe, List<String> args) =>
      Process.run(exe, args);

  /// Resolves a system admin utility (`getcap`, `setcap`, `pkexec`) even when
  /// `/usr/sbin` or `/sbin` is omitted from a non-root user's `$PATH`.
  static Future<String?> findBinary(
    String name, {
    ProcessRunner run = _defaultRun,
  }) async {
    for (final candidate in [
      '/usr/sbin/$name',
      '/sbin/$name',
      '/usr/bin/$name',
      '/bin/$name',
    ]) {
      if (File(candidate).existsSync()) return candidate;
    }
    try {
      final res = await run('which', [name]);
      if (res.exitCode == 0) {
        final found = res.stdout.toString().trim().split('\n').first.trim();
        if (found.isNotEmpty) return found;
      }
    } catch (_) {}
    return null;
  }

  /// Parses `getcap <path>` output across libcap versions:
  /// - libcap < 2.43: `/path/xray = cap_net_admin,cap_net_bind_service,cap_net_raw+ep`
  /// - libcap >= 2.43: `/path/xray cap_net_bind_service,cap_net_admin,cap_net_raw=ep`
  static bool parseGetcapOutput(String stdout) {
    final lower = stdout.toLowerCase();
    if (!lower.contains('cap_net_admin')) return false;
    // Must grant effective + permitted (`+ep`, `=ep`, `=eip`, `+eip`, etc.).
    final clauses = RegExp(r'([a-z0-9_,]+)\s*[=+]([eip]+)').allMatches(lower);
    var hasNetAdmin = false;
    var hasNetRaw = false;
    var hasNetBind = false;
    for (final m in clauses) {
      final caps = m.group(1)!.split(',').map((s) => s.trim()).toSet();
      final flags = m.group(2)!;
      if (!flags.contains('e') || !flags.contains('p')) continue;
      if (caps.contains('cap_net_admin')) hasNetAdmin = true;
      if (caps.contains('cap_net_raw')) hasNetRaw = true;
      if (caps.contains('cap_net_bind_service')) hasNetBind = true;
    }
    return hasNetAdmin && hasNetRaw && hasNetBind;
  }

  /// Returns true if Linux reverse-path filtering (`rp_filter`) is compatible
  /// with asymmetric TUN + `SO_BINDTODEVICE` routing (i.e. not set to strict
  /// mode `1` on `all` or any active non-loopback interface).
  static bool isRpFilterCompatible({Directory? procConfDir}) {
    final dir = procConfDir ?? Directory('/proc/sys/net/ipv4/conf');
    if (!dir.existsSync()) return true;
    try {
      for (final entry in dir.listSync()) {
        if (entry is! Directory) continue;
        final name = entry.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .lastOrNull;
        if (name == null || name == 'lo' || name == 'default') continue;
        final f = File('${entry.path}/rp_filter');
        if (!f.existsSync()) continue;
        if (f.readAsStringSync().trim() == '1') return false;
      }
    } catch (_) {
      return true;
    }
    return true;
  }

  /// Returns true when the Linux host has IPv6 enabled and a non-loopback
  /// default IPv6 route (`::/0`) in `/proc/net/ipv6_route`.
  static bool hasIpv6DefaultRoute({
    File? ipv6RouteFile,
    File? disableIpv6File,
  }) {
    try {
      final dis =
          disableIpv6File ?? File('/proc/sys/net/ipv6/conf/all/disable_ipv6');
      if (dis.existsSync() && dis.readAsStringSync().trim() == '1') {
        return false;
      }
      final routeFile = ipv6RouteFile ?? File('/proc/net/ipv6_route');
      if (!routeFile.existsSync()) return false;
      for (final raw in routeFile.readAsLinesSync()) {
        final parts = raw.trim().split(RegExp(r'\s+'));
        if (parts.length < 10) continue;
        final dest = parts[0];
        final prefixHex = parts[1];
        final iface = parts[9];
        if (dest == '00000000000000000000000000000000' &&
            prefixHex == '00' &&
            iface != 'lo' &&
            iface != 'rentgen0') {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// Returns true if [xrayPath] currently has the Linux capabilities required
  /// to create a TUN interface and manage routing rules without root.
  static Future<bool> hasCapabilities(
    String xrayPath, {
    ProcessRunner run = _defaultRun,
    String? getcapPath,
  }) async {
    if (!File(xrayPath).existsSync()) return false;
    final getcap = getcapPath ?? await findBinary('getcap', run: run);
    if (getcap == null) return false;
    try {
      final res = await run(getcap, [xrayPath]);
      if (res.exitCode != 0) return false;
      return parseGetcapOutput(res.stdout.toString());
    } catch (_) {
      return false;
    }
  }

  /// Returns true if both `xray` file capabilities and `rp_filter` are ready
  /// for rootless Linux TUN mode.
  static Future<bool> isTunReady(
    String xrayPath, {
    ProcessRunner run = _defaultRun,
    String? getcapPath,
    Directory? procConfDir,
  }) async {
    if (!isRpFilterCompatible(procConfDir: procConfDir)) return false;
    return hasCapabilities(xrayPath, run: run, getcapPath: getcapPath);
  }

  /// Prompts the user for administrator credentials via `pkexec`, applies
  /// `setcap cap_net_admin,cap_net_raw,cap_net_bind_service+ep` to [xrayPath],
  /// and relaxes strict `rp_filter=1` to loose mode (`2`) so `SO_BINDTODEVICE`
  /// return packets are not dropped on Ubuntu/Debian.
  static Future<LinuxCapsResult> grantCapabilities(
    String xrayPath, {
    ProcessRunner run = _defaultRun,
    String? pkexecPath,
    String? setcapPath,
    String? getcapPath,
    Directory? procConfDir,
  }) async {
    if (!File(xrayPath).existsSync()) {
      return const LinuxCapsResult(
        LinuxCapsOutcome.failed,
        message: 'Xray-core binary is not installed yet',
      );
    }

    final setcap = setcapPath ?? await findBinary('setcap', run: run);
    if (setcap == null) {
      return const LinuxCapsResult(
        LinuxCapsOutcome.failed,
        message:
            'setcap not found — install libcap2-bin (Ubuntu/Debian) or libcap (Fedora/Arch)',
      );
    }

    final pkexec = pkexecPath ?? await findBinary('pkexec', run: run);
    if (pkexec == null) {
      return LinuxCapsResult(
        LinuxCapsOutcome.failed,
        message:
            'pkexec not found — run manually: sudo $setcap $requiredCapSpec "$xrayPath"',
      );
    }

    try {
      final res = await run(pkexec, [
        '/bin/sh',
        '-c',
        _setupScript,
        'rentgen-tun-setup',
        setcap,
        requiredCapSpec,
        xrayPath,
      ]);
      if (res.exitCode == 126 || res.exitCode == 127) {
        return const LinuxCapsResult(
          LinuxCapsOutcome.cancelled,
          message: 'Password prompt cancelled',
        );
      }
      if (res.exitCode != 0) {
        final err = '${res.stderr}${res.stdout}'.trim();
        return LinuxCapsResult(
          LinuxCapsOutcome.failed,
          message:
              err.isEmpty ? 'pkexec exited with code ${res.exitCode}' : err,
        );
      }
    } on ProcessException catch (e) {
      return LinuxCapsResult(
        LinuxCapsOutcome.failed,
        message: 'Failed to launch pkexec: ${e.message}',
      );
    }

    final verified = await hasCapabilities(
      xrayPath,
      run: run,
      getcapPath: getcapPath,
    );
    if (!verified) {
      return const LinuxCapsResult(
        LinuxCapsOutcome.failed,
        message: 'Capabilities could not be verified on Xray-core binary',
      );
    }
    if (!isRpFilterCompatible(procConfDir: procConfDir)) {
      return const LinuxCapsResult(
        LinuxCapsOutcome.failed,
        message:
            'Strict rp_filter is still enabled — run: sudo sysctl -w net.ipv4.conf.all.rp_filter=2',
      );
    }
    return const LinuxCapsResult(LinuxCapsOutcome.granted);
  }
}
