import 'dart:io';

/// Outcome of attempting to grant Linux TUN capabilities (`setcap` via `pkexec`).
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

/// Checks and grants Linux file capabilities (`CAP_NET_ADMIN`, `CAP_NET_RAW`,
/// `CAP_NET_BIND_SERVICE`) on the `xray` binary so TUN mode works without
/// running the entire GUI as root.
///
/// Uses `pkexec` to display the desktop environment's native password prompt.
abstract final class LinuxTunCaps {
  static const requiredCapSpec = 'cap_net_admin,cap_net_raw,cap_net_bind_service+ep';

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
    var hasNetBind = false;
    for (final m in clauses) {
      final caps = m.group(1)!.split(',').map((s) => s.trim()).toSet();
      final flags = m.group(2)!;
      if (!flags.contains('e') || !flags.contains('p')) continue;
      if (caps.contains('cap_net_admin')) hasNetAdmin = true;
      if (caps.contains('cap_net_bind_service')) hasNetBind = true;
    }
    return hasNetAdmin && hasNetBind;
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

  /// Prompts the user for administrator credentials via `pkexec` and applies
  /// `setcap cap_net_admin,cap_net_raw,cap_net_bind_service+ep` to [xrayPath].
  static Future<LinuxCapsResult> grantCapabilities(
    String xrayPath, {
    ProcessRunner run = _defaultRun,
    String? pkexecPath,
    String? setcapPath,
    String? getcapPath,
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
        message: 'setcap not found — install libcap2-bin (Ubuntu/Debian) or libcap (Fedora/Arch)',
      );
    }

    final pkexec = pkexecPath ?? await findBinary('pkexec', run: run);
    if (pkexec == null) {
      return LinuxCapsResult(
        LinuxCapsOutcome.failed,
        message: 'pkexec not found — run manually: sudo $setcap $requiredCapSpec "$xrayPath"',
      );
    }

    try {
      final res = await run(pkexec, [setcap, requiredCapSpec, xrayPath]);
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
          message: err.isEmpty ? 'pkexec exited with code ${res.exitCode}' : err,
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
    return const LinuxCapsResult(LinuxCapsOutcome.granted);
  }
}
