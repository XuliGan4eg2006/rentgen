import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import 'http.dart';
import 'paths.dart';

class CoreRelease {
  CoreRelease(this.tag, this.assetUrl, this.digestUrl);
  final String tag;
  final String assetUrl;
  final String? digestUrl;

  String get version => tag.startsWith('v') ? tag.substring(1) : tag;
}

/// Finds, downloads and updates the Xray-core binary and geo files.
class CoreInstaller {
  CoreInstaller(this.paths);
  final AppPaths paths;

  bool get isInstalled => File(paths.xrayBinary).existsSync();
  bool get hasGeoip => File(paths.geoip).existsSync();
  bool get hasGeosite => File(paths.geosite).existsSync();

  /// Copies the pinned `xray` binary and geo assets shipped inside the desktop
  /// app bundle into [AppPaths.coreDir] on first launch or after an app upgrade.
  /// Returns true when the binary or geo assets were seeded/updated.
  Future<bool> seedFromBundle() async {
    final bundleDir = paths.bundledCoreDir;
    if (bundleDir == null || !bundleDir.existsSync()) return false;

    final binName = Platform.isWindows ? 'xray.exe' : 'xray';
    final bundledBin = File('${bundleDir.path}/$binName');
    if (!bundledBin.existsSync()) return false;

    final versionFile = File('${bundleDir.path}/VERSION');
    final bundledVersion = versionFile.existsSync()
        ? versionFile.readAsStringSync().trim()
        : '${bundledBin.lengthSync()}';
    final stampFile = File(paths.bundledStampFile);
    final currentStamp =
        stampFile.existsSync() ? stampFile.readAsStringSync().trim() : '';

    final needsBin = !isInstalled ||
        (bundledVersion.isNotEmpty && currentStamp != bundledVersion);
    var seeded = false;

    await paths.coreDir.create(recursive: true);

    if (needsBin) {
      final tmp = File('${paths.xrayBinary}.tmp');
      await bundledBin.copy(tmp.path);
      await tmp.rename(paths.xrayBinary);
      if (!Platform.isWindows) {
        await Process.run('chmod', ['755', paths.xrayBinary]);
      }
      seeded = true;
    }

    for (final name in ['geoip.dat', 'geosite.dat', 'wintun.dll']) {
      final src = File('${bundleDir.path}/$name');
      final dst = File('${paths.coreDir.path}/$name');
      if (!src.existsSync()) continue;
      if (!dst.existsSync() ||
          (bundledVersion.isNotEmpty && currentStamp != bundledVersion)) {
        final tmp = File('${dst.path}.tmp');
        await src.copy(tmp.path);
        await tmp.rename(dst.path);
        seeded = true;
      }
    }

    if (bundledVersion.isNotEmpty && currentStamp != bundledVersion) {
      await stampFile.writeAsString('$bundledVersion\n');
    }
    return seeded;
  }

  DateTime? get geoUpdatedAt {
    final f = File(paths.geosite);
    return f.existsSync() ? f.lastModifiedSync() : null;
  }

  /// "26.11.9", or null if not installed / not runnable.
  Future<String?> installedVersion() async {
    if (!isInstalled) return null;
    try {
      final r = await Process.run(paths.xrayBinary, ['version']);
      final m = RegExp(r'Xray (\S+)').firstMatch(r.stdout.toString());
      return m?.group(1);
    } catch (_) {
      return null;
    }
  }

  static String get _assetName {
    final abi = Abi.current();
    if (Platform.isMacOS) {
      return abi == Abi.macosArm64 ? 'Xray-macos-arm64-v8a.zip' : 'Xray-macos-64.zip';
    }
    if (Platform.isLinux) {
      return abi == Abi.linuxArm64 ? 'Xray-linux-arm64-v8a.zip' : 'Xray-linux-64.zip';
    }
    if (Platform.isWindows) {
      return abi == Abi.windowsArm64 ? 'Xray-windows-arm64-v8a.zip' : 'Xray-windows-64.zip';
    }
    throw UnsupportedError('No Xray-core build for this platform');
  }

  Future<CoreRelease> latestRelease({int? proxyPort}) async {
    final body = await httpGetString(
      Uri.parse('https://api.github.com/repos/XTLS/Xray-core/releases/latest'),
      proxyPort: proxyPort,
    );
    final j = jsonDecode(body) as Map;
    final assets = (j['assets'] as List).cast<Map>();
    String? url(String name) =>
        assets.where((a) => a['name'] == name).map((a) => a['browser_download_url'] as String).firstOrNull;
    final asset = url(_assetName);
    if (asset == null) throw StateError('Release has no $_assetName');
    return CoreRelease(j['tag_name'] as String, asset, url('$_assetName.dgst'));
  }

  /// Downloads [release], verifies its SHA-256 and installs xray + geo files.
  Future<void> install(
    CoreRelease release, {
    int? proxyPort,
    void Function(double progress)? onProgress,
  }) async {
    final zip = await httpGet(
      Uri.parse(release.assetUrl),
      proxyPort: proxyPort,
      timeout: const Duration(minutes: 3),
      onProgress: (got, total) {
        if (total != null && total > 0) onProgress?.call(got / total);
      },
    );
    if (zip.statusCode != 200) throw HttpException('Download failed: HTTP ${zip.statusCode}');

    if (release.digestUrl != null) {
      final dgst = await httpGetString(Uri.parse(release.digestUrl!), proxyPort: proxyPort);
      final expected = RegExp(r'SHA2-256=\s*([0-9a-f]{64})').firstMatch(dgst)?.group(1);
      final actual = sha256.convert(zip.bytes).toString();
      if (expected != null && expected != actual) {
        throw StateError('Checksum mismatch for ${release.tag}');
      }
    }

    final archive = ZipDecoder().decodeBytes(zip.bytes);
    await paths.coreDir.create(recursive: true);
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final name = f.name.split('/').last;
      if (!{'xray', 'xray.exe', 'geoip.dat', 'geosite.dat'}.contains(name)) continue;
      final out = File('${paths.coreDir.path}/$name');
      final tmp = File('${out.path}.tmp');
      await tmp.writeAsBytes(f.content);
      await tmp.rename(out.path);
    }
    if (!Platform.isWindows) {
      await Process.run('chmod', ['755', paths.xrayBinary]);
    }
  }

  /// Refreshes geoip.dat / geosite.dat from Loyalsoldier's rule set.
  Future<void> updateGeoFiles({int? proxyPort}) async {
    await paths.coreDir.create(recursive: true);
    const base = 'https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download';
    for (final name in ['geoip.dat', 'geosite.dat']) {
      final r = await httpGet(Uri.parse('$base/$name'), proxyPort: proxyPort, timeout: const Duration(minutes: 3));
      if (r.statusCode != 200 || r.bytes.length < 1024) {
        throw HttpException('Failed to download $name (HTTP ${r.statusCode})');
      }
      final out = File('${paths.coreDir.path}/$name');
      final tmp = File('${out.path}.tmp');
      await tmp.writeAsBytes(r.bytes);
      await tmp.rename(out.path);
    }
  }
}
