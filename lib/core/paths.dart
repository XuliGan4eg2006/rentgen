import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Filesystem locations used by the app.
class AppPaths {
  AppPaths._(this.root);
  final Directory root;

  static AppPaths? _instance;

  static Future<AppPaths> get() async {
    if (_instance != null) return _instance!;
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return _instance = AppPaths._(dir);
  }

  /// Overrides the root (tests).
  static void overrideForTests(Directory dir) => _instance = AppPaths._(dir);

  Directory get coreDir => Directory('${root.path}/core');
  String get xrayBinary => '${coreDir.path}/${Platform.isWindows ? 'xray.exe' : 'xray'}';
  String get geoip => '${coreDir.path}/geoip.dat';
  String get geosite => '${coreDir.path}/geosite.dat';
  Directory get runDir => Directory('${root.path}/run');
  String get runConfig => '${runDir.path}/config.json';
  String get pidFile => '${runDir.path}/xray.pid';
  String get stateFile => '${root.path}/state.json';
}
