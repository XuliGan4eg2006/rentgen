import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'http.dart';

/// Metadata for a published GitHub Release of Rentgen.
class AppRelease {
  const AppRelease({
    required this.tag,
    required this.htmlUrl,
    this.isPrerelease = false,
  });

  final String tag;
  final String htmlUrl;
  final bool isPrerelease;

  String get version => tag.startsWith('v') || tag.startsWith('V')
      ? tag.substring(1)
      : tag;
}

/// Checks GitHub Releases for newer desktop builds of Rentgen and opens the
/// release page in the OS browser when the user clicks the notification.
abstract final class AppUpdater {
  /// Kept in sync with `pubspec.yaml` (enforced by `test/app_updater_test.dart`).
  static const currentVersion = '0.1.0';
  static const repo = 'XuliGan4eg2006/rentgen';

  static final latestReleaseApi = Uri.parse(
    'https://api.github.com/repos/$repo/releases/latest',
  );
  static const releasesPageUrl = 'https://github.com/$repo/releases/latest';

  static bool get isDesktop =>
      !kIsWeb && (Platform.isMacOS || Platform.isLinux || Platform.isWindows);

  /// Returns true when [candidate] is strictly newer than [current] using
  /// Semantic Versioning (ignoring leading `v` and build metadata `+...`).
  static bool isNewer(String candidate, String current) {
    final a = _parseSemver(candidate);
    final b = _parseSemver(current);
    if (a == null || b == null) return false;

    for (var i = 0; i < 3; i++) {
      if (a.core[i] != b.core[i]) return a.core[i] > b.core[i];
    }
    // Stable release beats prerelease of the same core version (0.2.0 > 0.2.0-rc1).
    if (a.pre.isEmpty && b.pre.isNotEmpty) return true;
    if (a.pre.isNotEmpty && b.pre.isEmpty) return false;
    if (a.pre.isEmpty && b.pre.isEmpty) return false;

    final len = a.pre.length < b.pre.length ? a.pre.length : b.pre.length;
    for (var i = 0; i < len; i++) {
      final left = a.pre[i];
      final right = b.pre[i];
      if (left == right) continue;
      final li = int.tryParse(left);
      final ri = int.tryParse(right);
      if (li != null && ri != null) return li > ri;
      return left.compareTo(right) > 0;
    }
    return a.pre.length > b.pre.length;
  }

  static ({List<int> core, List<String> pre})? _parseSemver(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    final plus = s.indexOf('+');
    if (plus >= 0) s = s.substring(0, plus);
    if (s.isEmpty) return null;

    String corePart = s;
    List<String> pre = const [];
    final dash = s.indexOf('-');
    if (dash >= 0) {
      corePart = s.substring(0, dash);
      pre = s.substring(dash + 1).split('.').where((e) => e.isNotEmpty).toList();
    }
    final parts = corePart.split('.');
    if (parts.isEmpty || parts.length > 3) return null;
    final nums = <int>[0, 0, 0];
    for (var i = 0; i < parts.length; i++) {
      final n = int.tryParse(parts[i]);
      if (n == null || n < 0) return null;
      nums[i] = n;
    }
    return (core: nums, pre: pre);
  }

  /// Parses the JSON returned by GitHub's `/releases/latest` endpoint.
  static AppRelease? parseReleaseJson(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    if (decoded['draft'] == true) return null;
    final tag = decoded['tag_name']?.toString().trim() ?? '';
    final url = decoded['html_url']?.toString().trim() ?? '';
    if (tag.isEmpty || url.isEmpty) return null;
    return AppRelease(
      tag: tag,
      htmlUrl: url,
      isPrerelease: decoded['prerelease'] == true,
    );
  }

  /// Queries GitHub Releases for the latest stable release.
  static Future<AppRelease?> fetchLatest({int? proxyPort}) async {
    final body = await httpGetString(
      latestReleaseApi,
      proxyPort: proxyPort,
      timeout: const Duration(seconds: 12),
    );
    return parseReleaseJson(body);
  }

  /// Opens [url] in the desktop OS default web browser.
  static Future<bool> openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return false;
    }
    try {
      if (Platform.isMacOS) {
        final r = await Process.run('open', [url]);
        return r.exitCode == 0;
      }
      if (Platform.isLinux) {
        final r = await Process.run('xdg-open', [url]);
        return r.exitCode == 0;
      }
      if (Platform.isWindows) {
        final r = await Process.run('rundll32', [
          'url.dll,FileProtocolHandler',
          url,
        ]);
        return r.exitCode == 0;
      }
    } catch (_) {}
    return false;
  }
}
