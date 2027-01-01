import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/geo.dart';
import '../models/server.dart';

class StoredState {
  StoredState({
    this.subscriptions = const [],
    this.servers = const [],
    this.selectedId,
    this.userGeo,
  });

  final List<Subscription> subscriptions;
  final List<Server> servers;
  final String? selectedId;
  final IpGeo? userGeo;
}

/// Persists subscriptions and servers as JSON (file is chmod 600 — it holds credentials).
class Storage {
  Storage(this.path);
  final String? path;
  Timer? _debounce;

  Future<StoredState> load() async {
    final p = path;
    if (p == null || !File(p).existsSync()) return StoredState();
    try {
      final j = jsonDecode(await File(p).readAsString()) as Map<String, dynamic>;
      return StoredState(
        subscriptions: [
          for (final s in (j['subscriptions'] as List? ?? const []))
            Subscription.fromJson((s as Map).cast<String, dynamic>()),
        ],
        servers: [
          for (final s in (j['servers'] as List? ?? const []))
            Server.fromJson((s as Map).cast<String, dynamic>()),
        ],
        selectedId: j['selectedId'] as String?,
        userGeo: IpGeo.fromJson(j['userGeo']),
      );
    } catch (_) {
      // Corrupt file: keep a copy and start fresh.
      try {
        await File(p).copy('$p.corrupt');
      } catch (_) {}
      return StoredState();
    }
  }

  void save(StoredState Function() snapshot) {
    if (path == null) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => _write(snapshot()));
  }

  Future<void> flush(StoredState state) async {
    _debounce?.cancel();
    await _write(state);
  }

  Future<void> _write(StoredState s) async {
    final p = path;
    if (p == null) return;
    final data = jsonEncode({
      'version': 1,
      'subscriptions': [for (final x in s.subscriptions) x.toJson()],
      'servers': [for (final x in s.servers) x.toJson()],
      'selectedId': s.selectedId,
      'userGeo': s.userGeo?.toJson(),
    });
    final tmp = File('$p.tmp');
    await tmp.writeAsString(data, flush: true);
    if (!Platform.isWindows && !Platform.isAndroid && !Platform.isIOS) {
      await Process.run('chmod', ['600', tmp.path]);
    }
    await tmp.rename(p);
  }
}
