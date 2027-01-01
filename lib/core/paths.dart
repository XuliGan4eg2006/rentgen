import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Filesystem locations used by the app.
class AppPaths {
  AppPaths._(this.root, {Directory? bundledCoreDir})
    : _bundledCoreDirOverride = bundledCoreDir;

  final Directory root;
  final Directory? _bundledCoreDirOverride;

  static AppPaths? _instance;

  static Future<AppPaths> get() async {
    if (_instance != null) return _instance!;
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return _instance = AppPaths._(dir);
  }

  /// Overrides the root (and optional bundled core directory) in tests.
  static void overrideForTests(Directory dir, {Directory? bundledCoreDir}) =>
      _instance = AppPaths._(dir, bundledCoreDir: bundledCoreDir);

  /// Directory containing the `xray` binary + geo files shipped inside the
  /// desktop app bundle (`rentgen.app/Contents/Resources/xray-core` on macOS,
  /// `<bundle>/data/xray-core` on Linux/Windows).
  Directory? get bundledCoreDir {
    if (_bundledCoreDirOverride != null) return _bundledCoreDirOverride;
    if (Platform.isAndroid || Platform.isIOS) return null;
    try {
      var exe = Platform.resolvedExecutable;
      try {
        exe = File(exe).resolveSymbolicLinksSync();
      } catch (_) {}
      final binDir = File(exe).parent;
      if (Platform.isMacOS) {
        return Directory('${binDir.parent.path}/Resources/xray-core');
      }
      return Directory('${binDir.path}/data/xray-core');
    } catch (_) {
      return null;
    }
  }

  Directory get coreDir => Directory('${root.path}/core');
  String get xrayBinary =>
      '${coreDir.path}/${Platform.isWindows ? 'xray.exe' : 'xray'}';
  String get geoip => '${coreDir.path}/geoip.dat';
  String get geosite => '${coreDir.path}/geosite.dat';
  String get bundledStampFile => '${coreDir.path}/.bundled-version';
  Directory get runDir => Directory('${root.path}/run');
  String get runConfig => '${runDir.path}/config.json';
  String get pidFile => '${runDir.path}/xray.pid';
  String get stateFile => '${root.path}/state.json';
}
