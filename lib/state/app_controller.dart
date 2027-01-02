import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/android_core.dart';
import '../core/app_updater.dart';
import '../core/config_builder.dart';
import '../core/core_installer.dart';
import '../core/geo.dart';
import '../core/http.dart';
import '../core/latency.dart';
import '../core/linux_tun_caps.dart';
import '../core/native_tun.dart';
import '../core/paths.dart';
import '../core/platform_integration.dart';
import '../core/proxy_core.dart';
import '../core/subscription_parser.dart';
import '../core/system_proxy.dart';
import '../core/watchdog.dart';
import '../l10n/app_strings.dart';
import '../models/core_activity.dart';
import '../models/log_entry.dart';
import '../models/server.dart';
import '../theme/tokens.dart';
import 'log_store.dart';
import 'settings.dart';
import 'storage.dart';

enum ConnectionStatus { disconnected, connecting, connected, disconnecting }

/// Result of importing pasted text or a subscription.
class ImportResult {
  ImportResult(this.added, this.skipped);
  final int added;
  final List<String> skipped;
}

/// Single source of truth for connection state, servers and subscriptions.
class AppController extends ChangeNotifier {
  AppController({
    ProxyCore? core,
    SettingsStore? settings,
    LogStore? logs,
    this.paths,
    this.enableSystemIntegration = true,
    Future<IpGeo?> Function({int? proxyPort})? lookupExit,
    NativeTunSession Function(void Function(String) onLine)? createTunSession,
    Future<AppRelease?> Function({int? proxyPort})? checkAppUpdateFn,
    Future<bool> Function(String url)? openExternalUrlFn,
  }) : settings = settings ?? SettingsStore(),
       logs = logs ?? LogStore(),
       _core = core ??
           (!kIsWeb && Platform.isAndroid
               ? AndroidXrayCore()
               : !kIsWeb && Platform.isIOS
               ? IosXrayCore()
               : XrayCore(paths!)),
       _lookupExitFn = lookupExit,
       _tunSessionFactory = createTunSession,
       _checkUpdateFn = checkAppUpdateFn,
       _openUrlFn = openExternalUrlFn,
       installer = paths == null ||
               (!kIsWeb && (Platform.isAndroid || Platform.isIOS))
           ? null
           : CoreInstaller(paths),
       _storage = Storage(paths?.stateFile) {
    watchdog = ConnectionWatchdog(
      settings: this.settings,
      paths: paths,
      isConnected: () => isConnected,
      currentServer: () => selected,
      servers: () => _servers,
      activateServer: _activateServerForWatchdog,
      probeCandidate: _core is AndroidXrayCore
          ? (server, timeout, url) async {
              final results = await (_core).pingBatch(
                [server],
                url: url,
                timeoutSeconds: timeout.inSeconds.clamp(1, 60),
              );
              final res = results.isNotEmpty ? results.first : null;
              if (res == null || !res.ok || res.delayMs == null) {
                throw StateError(res?.error.isNotEmpty == true ? res!.error : 'probe failed');
              }
              return res.delayMs!;
            }
          : null,
      isCoreProbing: () => _coreActivity.probeState == CoreProbeState.probing,
      onLog: (level, message) => this.logs.log(level, 'watchdog', message),
      onNotify: _say,
    )..addListener(notifyListeners);
  }

  final SettingsStore settings;
  final LogStore logs;
  final AppPaths? paths;
  late final ConnectionWatchdog watchdog;

  /// Off in tests: no system proxy, geo lookups, tray or launch agents.
  final bool enableSystemIntegration;

  final ProxyCore _core;
  final Future<IpGeo?> Function({int? proxyPort})? _lookupExitFn;
  final NativeTunSession Function(void Function(String) onLine)?
      _tunSessionFactory;
  final Future<AppRelease?> Function({int? proxyPort})? _checkUpdateFn;
  final Future<bool> Function(String url)? _openUrlFn;
  NativeTunSession? _tunSession;
  Map<String, dynamic>? _activeRunConfig;
  final CoreInstaller? installer;
  final Storage _storage;
  TrayBridge? _tray;

  final _messages = StreamController<String>.broadcast();

  /// User-facing notifications (shown as toasts).
  Stream<String> get messages => _messages.stream;
  void _say(String m) => _messages.add(m);

  final List<StreamSubscription<dynamic>> _subs = [];
  bool _initialized = false;

  // ---------------------------------------------------------------- init

  Future<void> init({void Function()? onShowWindow}) async {
    if (_initialized) return;
    _initialized = true;
    _subs
      ..add(
        _core.logs.listen((e) {
          final min = settings.logLevel.level;
          if (min != null && e.level.index >= min.index) logs.add(e);
        }),
      )
      ..add(
        _core.traffic.listen((s) {
          if (_status != ConnectionStatus.connected) return;
          _traffic = s;
          if (_trafficHistory.length == trafficHistoryLength) {
            _trafficHistory.removeAt(0);
          }
          _trafficHistory.add(s);
          trafficNotifier.value = s;
        }),
      )
      ..add(
        _core.activity.listen((a) {
          if (_status == ConnectionStatus.disconnected && a.running) return;
          _coreActivity = a;
          _maybeRefreshExitOnSwitch(a);
          coreActivityNotifier.value = a;
          final summary = _widgetCoreSummary(a);
          if (summary != _lastWidgetCoreSummary) {
            _lastWidgetCoreSummary = summary;
            _scheduleAndroidWidgetSync(includeConfigs: false);
          }
        }),
      )
      ..add(_core.crashes.listen((code) => _onCoreCrash(code)));

    await settings.load();
    final stored = await _storage.load();
    _subscriptions = [...stored.subscriptions];
    _servers = [...stored.servers];
    _selectedId =
        stored.selectedId ?? (_servers.isNotEmpty ? autoServerId : null);
    userGeo = stored.userGeo;
    _lastSettingsSignature = _settingsSignature();
    _lastMode = settings.mode;
    _lastLaunchAtLogin = settings.launchAtLogin;
    _lastWatchdogEnabled = settings.watchdogEnabled;
    settings.addListener(_onSettingsChanged);
    watchdog.start();
    notifyListeners();

    final core = _core;
    if (core is XrayCore) await core.killOrphan();
    if (enableSystemIntegration &&
        await SystemProxy.isPointingAt(settings.httpPort)) {
      await SystemProxy.disable();
      logs.log(
        LogLevel.warning,
        'proxy',
        'cleared system proxy left over from a previous session',
      );
    }

    if (enableSystemIntegration && !kIsWeb && Platform.isMacOS) {
      _tray = TrayBridge(
        onToggleConnection: toggleConnection,
        onShowWindow: onShowWindow ?? () {},
        onWake: _onSystemWake,
      );
      _syncTray();
    }

    if (core is AndroidXrayCore) {
      coreVersion = await core.xrayVersion();
      if (core is! IosXrayCore) {
        final dyn = await core.dynamicColors();
        AppColors.setDynamicPalette(dyn, enable: settings.dynamicColor);
        supportsDynamicColor = AppColors.hasDynamicPalette;
      }
    } else {
      if (installer != null && await installer!.seedFromBundle()) {
        logs.log(LogLevel.info, 'core', 'prepared bundled Xray-core');
      }
      coreVersion = await installer?.installedVersion();
      await refreshLinuxTunCaps();
    }
    notifyListeners();

    if (core is AndroidXrayCore && await core.isActiveOnSystem()) {
      core.attachRunning(metricsPort: _metricsPort);
      _status = ConnectionStatus.connected;
      _connectedAt = DateTime.now();
      _clock?.cancel();
      _clock = Timer.periodic(
        const Duration(seconds: 1),
        (_) => clockTickNotifier.value++,
      );
      logs.log(
        LogLevel.info,
        'vpn',
        'reattached to active ${core.platformLabel} VPN',
      );
      notifyListeners();
    } else if (enableSystemIntegration &&
        !kIsWeb &&
        Platform.isMacOS &&
        settings.mode == ConnectionMode.tun) {
      await _tryRestoreTun();
    }
    if (core is AndroidXrayCore && core is! IosXrayCore) {
      await syncFromAndroidWidget();
      _scheduleAndroidWidgetSync(includeConfigs: true);
    }
    if (enableSystemIntegration) unawaited(_refreshUserGeo());
    if ((enableSystemIntegration && AppUpdater.isDesktop) ||
        _checkUpdateFn != null) {
      unawaited(checkAppUpdate(silent: true));
    }
    unawaited(_updateDueSubscriptions());
    if (settings.connectOnLaunch &&
        _servers.isNotEmpty &&
        _status == ConnectionStatus.disconnected) {
      unawaited(connect());
    }
  }

  Future<void> _tryRestoreTun() async {
    try {
      final session = (_tunSessionFactory ??
          (onLine) => NativeTunSession(onLine: onLine))(_onTunLine);
      if (await session.restore()) {
        _tunSession = session;
        _status = ConnectionStatus.connected;
        _connectedAt = DateTime.now();
        _clock?.cancel();
        _clock = Timer.periodic(
          const Duration(seconds: 1),
          (_) => clockTickNotifier.value++,
        );
        unawaited(session.exitCode.then((_) => _onTunExit(session)));
        logs.log(LogLevel.info, 'tun', 'reattached to active macOS VPN tunnel');
        notifyListeners();
        _syncTray();
      }
    } catch (_) {
      // Native VPN channel may not be present in unsigned local builds.
    }
  }

  void _onTunLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    final level = trimmed.startsWith('rentgen-error:')
        ? LogLevel.error
        : LogLevel.info;
    logs.log(level, 'tun', trimmed);
  }

  Future<void> _onTunExit(NativeTunSession session) async {
    if (!identical(_tunSession, session)) return;
    _tunSession = null;
    if (_status != ConnectionStatus.connected) return;
    await _teardown();
    _status = ConnectionStatus.disconnected;
    notifyListeners();
    _syncTray();
  }

  void _onSystemWake() {
    if (!isConnected || !settings.reconnectAutomatically) return;
    logs.log(LogLevel.info, 'core', 'system woke from sleep — checking tunnel');
    if (enableSystemIntegration &&
        settings.mode == ConnectionMode.systemProxy) {
      unawaited(
        SystemProxy.enable(
          httpPort: settings.httpPort,
          socksPort: settings.socksPort,
        ),
      );
    }
    watchdog.kicked(delay: const Duration(seconds: 1));
  }

  Future<void> _refreshUserGeo() async {
    final g = await lookupIpGeo();
    if (g == null || isConnected) return;
    userGeo = g;
    _persist();
    notifyListeners();
  }

  // ---------------------------------------------------------------- state

  ConnectionStatus _status = ConnectionStatus.disconnected;
  ConnectionStatus get status => _status;
  bool get isConnected => _status == ConnectionStatus.connected;
  bool get isBusy =>
      _status == ConnectionStatus.connecting ||
      _status == ConnectionStatus.disconnecting;

  int? get corePid => _core.pid;

  /// True on Android where `VpnService.Builder` supports per-app split tunneling.
  bool get supportsSplitTunneling =>
      _core is AndroidXrayCore && _core is! IosXrayCore;

  /// Lists installed Android applications for the per-app split tunneling picker.
  Future<List<InstalledApp>> installedAndroidApps() async {
    final core = _core;
    if (core is AndroidXrayCore && core is! IosXrayCore) {
      return core.installedApps();
    }
    return const [];
  }

  /// True on Android 12+ when a Material You wallpaper palette is available.
  bool supportsDynamicColor = false;

  List<Server> _servers = [];
  List<Server> get servers => _servers;

  List<Subscription> _subscriptions = [];
  List<Subscription> get subscriptions => _subscriptions;

  Subscription? subscriptionById(String? id) {
    for (final s in _subscriptions) {
      if (s.id == id) return s;
    }
    return null;
  }

  String sourceName(Server s) =>
      subscriptionById(s.subscriptionId)?.name ??
      tr('Manual', ru: 'Вручную', zh: '手动');

  /// Sentinel selection id for the built-in Auto (Fastest) profile.
  static const autoServerId = '__rentgen_auto__';

  String? _selectedId;
  String? _connectedServerId;

  /// True when the built-in Auto (Fastest) profile is selected (the default).
  bool get isAutoSelected =>
      _servers.isNotEmpty &&
      (_selectedId == null || _selectedId == autoServerId);

  /// The fastest reachable server by measured latency, falling back to the
  /// first non-failed server (or the first server if all failed or none have
  /// been pinged yet).
  Server? get fastestServer {
    if (_servers.isEmpty) return null;
    Server? best;
    for (final s in _servers) {
      if (s.pingFailed || s.pingMs == null) continue;
      if (best == null || s.pingMs! < best.pingMs!) best = s;
    }
    if (best != null) return best;
    for (final s in _servers) {
      if (!s.pingFailed) return s;
    }
    return _servers.first;
  }

  Server? get selected {
    if (_servers.isEmpty) return null;
    if (isAutoSelected) {
      if (_connectedServerId != null) {
        final active = byId(_connectedServerId!);
        if (active != null) return active;
      }
      return fastestServer;
    }
    return byId(_selectedId!) ?? fastestServer;
  }

  Server? byId(String id) {
    for (final s in _servers) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// The user's own location (direct connection).
  IpGeo? userGeo;
  GeoPoint? get userLocation =>
      userGeo == null ? null : GeoPoint(userGeo!.lat, userGeo!.lon);

  /// Exit IP while connected.
  String? exitIp;

  DateTime? _connectedAt;
  Duration get sessionDuration => _connectedAt == null
      ? Duration.zero
      : DateTime.now().difference(_connectedAt!);

  String get sessionLabel {
    final d = sessionDuration;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
  }

  TrafficSample? _traffic;
  TrafficSample? get traffic => isConnected ? _traffic : null;

  /// Scoped notifier for 1-second traffic updates (avoids rebuilding the whole
  /// app tree every second).
  final ValueNotifier<TrafficSample?> trafficNotifier = ValueNotifier(null);

  CoreActivity _coreActivity = CoreActivity.idle;

  /// Live snapshot of what Xray-core is doing right now (balancers,
  /// observatory probes, per-outbound traffic, recent routes).
  CoreActivity get coreActivity => _coreActivity;

  /// Scoped notifier for live Xray core telemetry updates.
  final ValueNotifier<CoreActivity> coreActivityNotifier = ValueNotifier(
    CoreActivity.idle,
  );

  /// Scoped 1-second ticker for session duration & countdown labels.
  final ValueNotifier<int> clockTickNotifier = ValueNotifier(0);

  /// How many one-second samples [trafficHistory] keeps (one minute).
  static const trafficHistoryLength = 60;
  final List<TrafficSample> _trafficHistory = [];

  /// The last [trafficHistoryLength] traffic samples of the current session,
  /// oldest first; empty while disconnected.
  List<TrafficSample> get trafficHistory =>
      UnmodifiableListView(_trafficHistory);

  bool testingLatency = false;
  final _pingStates = <String, PingStatus>{};
  int latencyCompleted = 0;
  int latencyTotal = 0;
  PingStatus pingStatus(String id) => _pingStates[id] ?? PingStatus.idle;
  bool updatingSubscriptions = false;

  /// Installed Xray-core version, null if missing.
  String? coreVersion;

  /// 0..1 while downloading the core, null otherwise.
  double? coreInstallProgress;
  bool updatingGeo = false;

  Timer? _clock;
  int _crashRetries = 0;
  String? _lastExitOutbound;
  DateTime? _lastExitLookupAt;

  int get _metricsPort =>
      settings.httpPort + 2 <= 65535 ? settings.httpPort + 2 : 10812;

  int get _apiPort => _metricsPort + 1 <= 65535 ? _metricsPort + 1 : 10813;

  /// Evaluates how [target] (domain, URL, or IP) routes through the active
  /// config (or the currently selected server's preview config when idle).
  RouteTestResult? testRoute(String target) {
    final trimmed = target.trim();
    if (trimmed.isEmpty) return null;
    final server = selected;
    final config =
        _activeRunConfig ??
        (server == null
            ? null
            : buildRunConfig(
                server,
                BuildOptions(
                  settings: settings,
                  metricsPort: _metricsPort,
                  apiPort: _apiPort,
                  hasGeoip: installer?.hasGeoip ?? false,
                  hasGeosite: installer?.hasGeosite ?? false,
                  localCountry: userGeo?.countryCode,
                ),
              ));
    if (config == null) return null;
    return evaluateRoute(
      config,
      trimmed,
      activity: isConnected ? _coreActivity : null,
    );
  }

  Future<void> overrideBalancer(String balancerTag, String? targetTag) async {
    if (!isConnected) return;
    try {
      await _core.overrideBalancer(balancerTag, targetTag);
      _say(
        targetTag == null || targetTag.isEmpty
            ? '$balancerTag set to automatic'
            : '$balancerTag pinned to ${CoreActivity.compactTag(targetTag)}',
      );
    } catch (e) {
      logs.log(LogLevel.error, 'balancer', 'override failed: $e');
      _say('Could not switch node: $e');
    }
  }

  // ---------------------------------------------------------- connection

  Future<void> toggleConnection() async {
    switch (_status) {
      case ConnectionStatus.disconnected:
        await connect();
      case ConnectionStatus.connected:
        await disconnect();
      default:
        break;
    }
  }

  Future<void> connect() => _connectInternal(notifyWatchdog: true);

  Future<void> _connectInternal({
    required bool notifyWatchdog,
    Server? serverOverride,
  }) async {
    if (_status != ConnectionStatus.disconnected) return;
    final server =
        serverOverride ?? (isAutoSelected ? fastestServer : selected);
    if (server == null) {
      _say('Add a subscription or server first');
      return;
    }
    _connectedServerId = server.id;
    if (isAutoSelected && serverOverride == null) {
      logs.log(
        LogLevel.info,
        'auto',
        server.pingMs != null
            ? 'Auto selected ${server.shortName} (${server.pingMs} ms)'
            : 'Auto selected ${server.shortName} (no ping yet)',
      );
    }
    _trafficHistory.clear();
    _status = ConnectionStatus.connecting;
    notifyListeners();
    _syncTray();
    try {
      final opts = BuildOptions(
        settings: settings,
        metricsPort: _metricsPort,
        apiPort: _apiPort,
        hasGeoip: _core is AndroidXrayCore || (installer?.hasGeoip ?? false),
        hasGeosite: _core is AndroidXrayCore || (installer?.hasGeosite ?? false),
        localCountry: userGeo?.countryCode,
      );

      if (_core is AndroidXrayCore) {
        final config = buildTunConfig(server, opts);
        _activeRunConfig = config;
        logs.log(
          LogLevel.info,
          'vpn',
          'starting ${_core.platformLabel} VPN for ${server.name} (${server.stack})',
        );
        await _core.start(
          config,
          readyPort: settings.socksPort,
          metricsPort: _metricsPort,
          serverName: server.shortName,
          splitTunnelMode: supportsSplitTunneling
              ? settings.splitTunnelMode.name
              : null,
          splitTunnelApps: supportsSplitTunneling
              ? settings.splitTunnelApps
              : null,
        );
      } else if (settings.mode == ConnectionMode.tun &&
          _tunSessionFactory == null &&
          !kIsWeb &&
          Platform.isLinux) {
        if (installer != null && !installer!.isInstalled) {
          await installer!.seedFromBundle();
        }
        if (installer != null && !installer!.isInstalled) {
          logs.log(LogLevel.info, 'core', 'Xray-core not found, downloading…');
          await installCore();
          if (!installer!.isInstalled) {
            throw CoreStartException('Xray-core is not installed');
          }
        }
        await refreshLinuxTunCaps();
        if (!linuxTunCapsGranted) {
          logs.log(
            LogLevel.info,
            'tun',
            'Xray-core lacks TUN capabilities — requesting elevation via pkexec',
          );
          final granted = await grantLinuxTunCaps();
          if (!granted) {
            throw CoreStartException(
              'TUN permissions were not granted — enter your password to allow TUN or switch to System proxy',
            );
          }
        }
        final includeIpv6 = LinuxTunCaps.hasIpv6DefaultRoute();
        final config = buildTunConfig(
          server,
          opts,
          linuxAutoRoute: true,
          includeIpv6: includeIpv6,
        );
        _activeRunConfig = config;
        logs.log(
          LogLevel.info,
          'tun',
          'starting Linux TUN (rentgen0${includeIpv6 ? ', IPv4+IPv6' : ', IPv4'}) for ${server.name} (${server.stack})',
        );
        await _core.start(
          config,
          readyPort: settings.socksPort,
          metricsPort: _metricsPort,
          apiPort: _apiPort,
        );
      } else if (settings.mode == ConnectionMode.tun &&
          _tunSessionFactory == null &&
          !kIsWeb &&
          Platform.isWindows) {
        if (installer != null && !installer!.isInstalled) {
          await installer!.seedFromBundle();
        }
        if (installer != null && !installer!.isInstalled) {
          logs.log(LogLevel.info, 'core', 'Xray-core not found, downloading…');
          await installCore();
          if (!installer!.isInstalled) {
            throw CoreStartException('Xray-core is not installed');
          }
        }
        final config = buildTunConfig(
          server,
          opts,
          windowsAutoRoute: true,
        );
        _activeRunConfig = config;
        logs.log(
          LogLevel.info,
          'tun',
          'starting Windows TUN (Wintun) for ${server.name} (${server.stack})',
        );
        try {
          await _core.start(
            config,
            readyPort: settings.socksPort,
            metricsPort: _metricsPort,
            apiPort: _apiPort,
          );
        } on CoreStartException catch (e) {
          final lower = e.message.toLowerCase();
          if (lower.contains('access is denied') ||
              lower.contains('privilege') ||
              lower.contains('wintun')) {
            throw CoreStartException(
              'Windows TUN requires Administrator privileges (right-click Rentgen → Run as administrator) or switch to System proxy — ${e.message}',
            );
          }
          rethrow;
        }
      } else if (settings.mode == ConnectionMode.tun) {
        final config = buildTunConfig(server, opts);
        _activeRunConfig = config;
        logs.log(
          LogLevel.info,
          'tun',
          'starting native VPN for ${server.name} (${server.stack})',
        );
        final session = (_tunSessionFactory ??
            (onLine) => NativeTunSession(onLine: onLine))(_onTunLine);
        _tunSession = session;
        try {
          await session.start(config);
        } on MissingPluginException {
          _tunSession = null;
          throw CoreStartException(
            'Native VPN is unavailable in this build — see docs/native-vpn.md or switch to System proxy',
          );
        }
        unawaited(session.exitCode.then((_) => _onTunExit(session)));
      } else {
        if (installer != null && !installer!.isInstalled) {
          await installer!.seedFromBundle();
        }
        if (installer != null && !installer!.isInstalled) {
          logs.log(LogLevel.info, 'core', 'Xray-core not found, downloading…');
          await installCore();
          if (!installer!.isInstalled) {
            throw CoreStartException('Xray-core is not installed');
          }
        }
        final config = buildRunConfig(server, opts);
        _activeRunConfig = config;
        logs.log(
          LogLevel.info,
          'core',
          'starting ${server.name} (${server.stack})',
        );
        await _core.start(
          config,
          readyPort: settings.socksPort,
          metricsPort: _metricsPort,
          apiPort: _apiPort,
        );

        if (enableSystemIntegration &&
            settings.mode == ConnectionMode.systemProxy) {
          final errors = await SystemProxy.enable(
            httpPort: settings.httpPort,
            socksPort: settings.socksPort,
          );
          for (final e in errors) {
            logs.log(LogLevel.warning, 'proxy', e);
          }
          if (errors.isNotEmpty) {
            _say(
              'Could not set the system proxy on every network service — see Logs',
            );
          }
        }
      }

      _status = ConnectionStatus.connected;
      _connectedAt = DateTime.now();
      _crashRetries = 0;
      _clock?.cancel();
      _clock = Timer.periodic(
        const Duration(seconds: 1),
        (_) => clockTickNotifier.value++,
      );
      _persist();
      if (enableSystemIntegration) unawaited(_lookupExit(server.id));
      if (notifyWatchdog) {
        watchdog.kicked(delay: const Duration(seconds: 3));
      }
    } catch (e) {
      logs.log(LogLevel.error, 'core', 'failed to connect: $e');
      _say('Connection failed: $e');
      if (_tunSession != null) {
        try {
          await _tunSession!.stop();
        } catch (_) {}
        _tunSession = null;
      }
      await _core.stop();
      _activeRunConfig = null;
      _connectedServerId = null;
      _status = ConnectionStatus.disconnected;
    }
    notifyListeners();
    _syncTray();
  }

  void _maybeRefreshExitOnSwitch(CoreActivity a) {
    if (!isConnected || !a.running || !a.hasBalancers) return;
    final next = a.activeOutbound;
    if (next == null) return;
    final prev = _lastExitOutbound;
    _lastExitOutbound = next;
    if (prev == null || prev == next) return;

    logs.log(
      LogLevel.info,
      'balancer',
      'active outbound changed: ${CoreActivity.compactTag(prev)} → ${CoreActivity.compactTag(next)}',
    );
    if (!enableSystemIntegration && _lookupExitFn == null) return;
    final serverId = selected?.id;
    if (serverId == null) return;
    final now = DateTime.now();
    if (_lastExitLookupAt != null &&
        now.difference(_lastExitLookupAt!) < const Duration(seconds: 5)) {
      return;
    }
    unawaited(_lookupExit(serverId));
  }

  Future<void> _lookupExit(String serverId) async {
    _lastExitLookupAt = DateTime.now();
    final g = await (_lookupExitFn ?? lookupIpGeo)(
      proxyPort: settings.httpPort,
    );
    if (!isConnected || selected?.id != serverId) return;
    if (g == null) {
      logs.log(LogLevel.warning, 'geo', 'could not determine the exit IP');
      return;
    }
    exitIp = g.ip;
    logs.log(
      LogLevel.info,
      'geo',
      'exit IP ${g.ip} · ${g.city ?? ''} ${g.countryCode ?? ''}'.trim(),
    );
    _replace(serverId, (s) => s.copyWith(exitGeo: g));
  }

  Future<void> disconnect() => _disconnectInternal(notifyWatchdog: true);

  Future<void> _disconnectInternal({required bool notifyWatchdog}) async {
    if (_status != ConnectionStatus.connected) return;
    if (notifyWatchdog) {
      watchdog.kicked(delay: const Duration(milliseconds: 500));
    }
    _status = ConnectionStatus.disconnecting;
    notifyListeners();
    _syncTray();
    await _teardown();
    _status = ConnectionStatus.disconnected;
    notifyListeners();
    _syncTray();
    if (notifyWatchdog) {
      watchdog.kicked(delay: const Duration(milliseconds: 500));
    }
  }

  Future<void> _teardown() async {
    if (enableSystemIntegration &&
        _core is! AndroidXrayCore &&
        settings.mode == ConnectionMode.systemProxy) {
      for (final e in await SystemProxy.disable()) {
        logs.log(LogLevel.warning, 'proxy', e);
      }
    }
    final tun = _tunSession;
    _tunSession = null;
    if (tun != null) {
      try {
        await tun.stop();
      } catch (e) {
        logs.log(LogLevel.warning, 'tun', 'failed to stop native VPN: $e');
      }
    }
    await _core.stop();
    _activeRunConfig = null;
    _connectedServerId = null;
    _clock?.cancel();
    _clock = null;
    _connectedAt = null;
    _traffic = null;
    _trafficHistory.clear();
    trafficNotifier.value = null;
    _coreActivity = CoreActivity.idle;
    coreActivityNotifier.value = CoreActivity.idle;
    _lastExitOutbound = null;
    _lastExitLookupAt = null;
    exitIp = null;
  }

  Future<void> _onCoreCrash(int code) async {
    if (_status != ConnectionStatus.connected) return;
    // On Android, exit code 0 signals an explicit disconnect from the system
    // VPN notification or Android VPN settings — do not undo the user's action.
    if (_core is AndroidXrayCore && code == 0) {
      await _teardown();
      _status = ConnectionStatus.disconnected;
      watchdog.kicked(delay: const Duration(milliseconds: 500));
      notifyListeners();
      _syncTray();
      return;
    }
    if (settings.reconnectAutomatically && _crashRetries < 3) {
      _crashRetries++;
      logs.log(
        LogLevel.warning,
        'core',
        'restarting Xray-core (attempt $_crashRetries of 3)',
      );
      _status = ConnectionStatus.disconnected;
      await Future<void>.delayed(Duration(seconds: _crashRetries));
      await connect();
      return;
    }
    await _teardown();
    _status = ConnectionStatus.disconnected;
    watchdog.kicked(delay: const Duration(milliseconds: 500));
    _say('Xray-core stopped unexpectedly — see Logs');
    notifyListeners();
    _syncTray();
  }

  /// Restarts the core so new settings take effect.
  Future<void> reconnect() async {
    if (!isConnected) return;
    await disconnect();
    await connect();
  }

  Future<void> selectServer(String id) async {
    if (id == _selectedId) return;
    final runningSame = isConnected && _connectedServerId == id;
    _selectedId = id;
    _persist();
    notifyListeners();
    _syncTray();
    watchdog.kicked(delay: const Duration(seconds: 3));
    if (isConnected && !runningSame) await reconnect();
  }

  /// Switches selection to the built-in Auto (Fastest) profile. If already
  /// connected to a different server than [fastestServer], reconnects to the
  /// fastest server; otherwise keeps the active tunnel uninterrupted.
  Future<void> selectAuto() async {
    if (_servers.isEmpty) return;
    final wasAuto = _selectedId == autoServerId;
    final prevRunningId = _connectedServerId;
    _selectedId = autoServerId;
    _persist();
    notifyListeners();
    _syncTray();
    watchdog.kicked(delay: const Duration(seconds: 3));
    final target = fastestServer;
    if (isConnected && target != null && target.id != prevRunningId) {
      await reconnect();
    } else if (!wasAuto && isConnected && target != null) {
      logs.log(
        LogLevel.info,
        'auto',
        'Auto mode active — already on fastest server ${target.shortName}',
      );
    }
  }

  /// Selects the Auto (Fastest) profile and connects if currently disconnected.
  Future<void> connectToAuto() async {
    if (!isAutoSelected) await selectAuto();
    if (_status == ConnectionStatus.disconnected) await connect();
  }

  Future<bool> _activateServerForWatchdog(String id) async {
    final target = byId(id);
    if (_closing || target == null) return false;
    final keepAuto = isAutoSelected;
    if (!keepAuto) {
      _selectedId = id;
    }
    _persist();
    notifyListeners();
    _syncTray();
    if (_status == ConnectionStatus.connected) {
      await _disconnectInternal(notifyWatchdog: false);
    }
    if (_status != ConnectionStatus.disconnected) return false;
    await _connectInternal(notifyWatchdog: false, serverOverride: target);
    return isConnected;
  }

  void toggleWatchdog() {
    final next = !settings.watchdogEnabled;
    settings.update((s) => s.watchdogEnabled = next);
    _say(next ? 'Watchdog enabled' : 'Watchdog disabled');
  }

  void checkWatchdogNow() {
    if (!settings.watchdogEnabled) {
      _say('Watchdog is off — enable it first');
      return;
    }
    watchdog.checkNow();
  }

  Future<void> connectTo(String id) async {
    if (id != _selectedId) await selectServer(id);
    if (_status == ConnectionStatus.disconnected) await connect();
  }

  /// Called before the app quits: restore the system proxy and stop xray.
  Future<void> shutdown() async {
    _closing = true;
    await watchdog.stop();
    await _latencyTester?.close();
    if (_status == ConnectionStatus.connected || _core.isRunning) {
      await _teardown();
      _status = ConnectionStatus.disconnected;
    }
    await _storage.flush(_snapshot());
  }

  // ------------------------------------------------------------ settings

  String? _lastSettingsSignature;
  ConnectionMode? _lastMode;
  bool? _lastLaunchAtLogin;
  bool _lastWatchdogEnabled = false;
  Timer? _settingsDebounce;

  String _settingsSignature() => [
    settings.socksPort,
    settings.httpPort,
    settings.allowLan,
    settings.routingPreset,
    settings.domainStrategy,
    settings.blockAds,
    settings.applyRoutingToJsonProfiles,
    settings.sniffingRouteOnly,
    for (final r in settings.customRules)
      '${r.enabled}:${r.action.name}:${r.matchType.name}:${r.pattern}',
    settings.splitTunnelMode.name,
    settings.splitTunnelApps.join(','),
    settings.remoteDns,
    settings.directDns,
    settings.fakeDns,
    settings.logLevel,
  ].join('|');

  void _syncDesktopAutostart(bool enabled) {
    if (!enableSystemIntegration || kIsWeb) return;
    if (Platform.isWindows) {
      const runKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
      final args = enabled
          ? [
              'add',
              runKey,
              '/v',
              'Rentgen',
              '/t',
              'REG_SZ',
              '/d',
              '"${Platform.resolvedExecutable}"',
              '/f',
            ]
          : ['delete', runKey, '/v', 'Rentgen', '/f'];
      unawaited(
        Process.run('reg', args).catchError((Object e) {
          logs.log(
            LogLevel.warning,
            'app',
            'could not update Windows autostart: $e',
          );
          return ProcessResult(0, 1, '', '');
        }),
      );
      return;
    }
    if (!Platform.isLinux) return;
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return;
    final configHome =
        Platform.environment['XDG_CONFIG_HOME'] ?? '$home/.config';
    final file = File('$configHome/autostart/dev.rentgen.rentgen.desktop');
    try {
      if (enabled) {
        file.parent.createSync(recursive: true);
        final exe = Platform.resolvedExecutable;
        file.writeAsStringSync(
          '[Desktop Entry]\n'
          'Type=Application\n'
          'Name=Rentgen\n'
          'Comment=GUI for Xray-core\n'
          'Exec=$exe\n'
          'Icon=dev.rentgen.rentgen\n'
          'Terminal=false\n'
          'X-GNOME-Autostart-enabled=true\n',
        );
      } else if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (e) {
      logs.log(LogLevel.warning, 'app', 'could not update Linux autostart: $e');
    }
  }

  void _onSettingsChanged() {
    if (settings.launchAtLogin != _lastLaunchAtLogin) {
      _lastLaunchAtLogin = settings.launchAtLogin;
      _syncDesktopAutostart(settings.launchAtLogin);
    }
    final wasWatchdogEnabled = _lastWatchdogEnabled;
    _lastWatchdogEnabled = settings.watchdogEnabled;
    AppColors.applyDynamic(settings.dynamicColor);
    L10n.setLanguage(settings.language);
    watchdog.onSettingsChanged(wasEnabled: wasWatchdogEnabled);
    _syncTray();
    if (settings.mode != _lastMode) {
      _lastMode = settings.mode;
      if (isConnected) {
        unawaited(reconnect());
      }
    }
    final sig = _settingsSignature();
    if (sig != _lastSettingsSignature) {
      _lastSettingsSignature = sig;
      _scheduleAndroidWidgetSync(includeConfigs: true);
      if (isConnected) {
        _settingsDebounce?.cancel();
        _settingsDebounce = Timer(const Duration(milliseconds: 700), () {
          logs.log(
            LogLevel.info,
            'core',
            'settings changed, restarting Xray-core',
          );
          reconnect();
        });
      }
    }
  }

  void _syncTray() {
    _scheduleAndroidWidgetSync(includeConfigs: false);
    if (_tray == null) return;
    final s = selected;
    final title = switch (_status) {
      ConnectionStatus.connected => 'Connected',
      ConnectionStatus.connecting => 'Connecting…',
      ConnectionStatus.disconnecting => 'Disconnecting…',
      ConnectionStatus.disconnected => 'Not connected',
    };
    _tray!
      ..setIcon(
        isBusy ? 'tray_busy' : (isConnected ? 'tray_connected' : 'tray_idle'),
        template: true,
      )
      ..setTooltip(
        isAutoSelected && s != null
            ? '$title · Auto (${s.shortName})'
            : '$title · ${s?.name ?? ''}',
      );
  }

  Timer? _widgetSyncTimer;
  bool _widgetSyncNeedsConfigs = false;
  String _lastWidgetCoreSummary = '';

  String _widgetCoreSummary(CoreActivity a) {
    if (!isConnected) return '';
    if (a.hasBalancers || a.hasObservatory) {
      return [
        if (a.activeOutbound != null)
          CoreActivity.compactTag(a.activeOutbound!)
        else if (a.probeState == CoreProbeState.probing)
          'Probing…',
        if (a.activeDelayMs != null) '${a.activeDelayMs} ms',
        if (a.totalNodeCount > 0) '${a.aliveCount}/${a.totalNodeCount} alive',
      ].join(' · ');
    }
    return a.activeOutbound != null
        ? CoreActivity.compactTag(a.activeOutbound!)
        : '';
  }

  void _scheduleAndroidWidgetSync({required bool includeConfigs}) {
    if (_closing || _core is! AndroidXrayCore || _core is IosXrayCore) return;
    if (includeConfigs) _widgetSyncNeedsConfigs = true;
    _widgetSyncTimer?.cancel();
    _widgetSyncTimer = Timer(
      Duration(milliseconds: _widgetSyncNeedsConfigs ? 350 : 80),
      () => unawaited(_pushAndroidWidgetState()),
    );
  }

  Future<void> _pushAndroidWidgetState() async {
    final core = _core;
    if (_closing || core is! AndroidXrayCore) return;
    final includeConfigs = _widgetSyncNeedsConfigs;
    _widgetSyncNeedsConfigs = false;
    final sel = selected;
    final auto = isAutoSelected;
    final fastest = fastestServer;
    final sorted = settings.defaultServerSort.apply(_servers);
    final serversPayload = jsonEncode([
      if (fastest != null)
        {
          'id': autoServerId,
          'name': 'Auto · ${fastest.shortName}',
          'cc': 'AUTO',
          'stack': 'Auto · Fastest',
          if (fastest.pingMs != null) 'pingMs': fastest.pingMs,
        },
      for (final s in sorted)
        {
          'id': s.id,
          'name': s.shortName,
          'cc': s.countryCode ?? '',
          'stack': s.stack,
          if (s.pingMs != null) 'pingMs': s.pingMs,
        },
    ]);
    Map<String, String>? configs;
    if (includeConfigs) {
      final opts = BuildOptions(
        settings: settings,
        metricsPort: _metricsPort,
        apiPort: _apiPort,
        hasGeoip: true,
        hasGeosite: true,
        localCountry: userGeo?.countryCode,
      );
      configs = <String, String>{};
      for (final s in sorted) {
        try {
          configs[s.id] = jsonEncode(buildTunConfig(s, opts));
        } catch (_) {}
      }
      if (fastest != null && configs[fastest.id] != null) {
        configs[autoServerId] = configs[fastest.id]!;
      }
    }
    await core.syncWidgetState(
      status: _status.name,
      selectedId: auto ? autoServerId : (sel?.id ?? ''),
      selectedName: sel == null
          ? ''
          : (auto ? 'Auto · ${sel.shortName}' : sel.shortName),
      selectedCountry: auto ? 'AUTO' : (sel?.countryCode ?? ''),
      selectedStack: sel?.stack ?? '',
      selectedPingMs: sel?.pingMs,
      exitIp: isConnected ? (exitIp ?? '') : '',
      coreSummary: _widgetCoreSummary(_coreActivity),
      serversJson: serversPayload,
      configs: configs,
      splitTunnelMode: settings.splitTunnelMode.name,
      splitTunnelApps: settings.splitTunnelApps,
    );
  }

  /// Reconciles Flutter state when the user interacted with a home-screen
  /// widget (switching servers or toggling VPN) while the app was backgrounded.
  Future<void> syncFromAndroidWidget() async {
    final core = _core;
    if (_closing || core is! AndroidXrayCore) return;
    final event = await core.consumeWidgetEvent();
    var changed = false;
    if (event.selectedId != null &&
        event.selectedId != _selectedId &&
        (event.selectedId == autoServerId || byId(event.selectedId!) != null)) {
      _selectedId = event.selectedId;
      _storage.save(_snapshot);
      changed = true;
    }

    final activeOnSystem = await core.isActiveOnSystem();
    if (activeOnSystem && _status == ConnectionStatus.disconnected) {
      core.attachRunning(metricsPort: _metricsPort);
      _status = ConnectionStatus.connected;
      _connectedAt ??= DateTime.now();
      _clock?.cancel();
      _clock = Timer.periodic(
        const Duration(seconds: 1),
        (_) => clockTickNotifier.value++,
      );
      changed = true;
    } else if (!activeOnSystem && _status == ConnectionStatus.connected) {
      await _teardown();
      _status = ConnectionStatus.disconnected;
      changed = true;
    }

    if (changed) notifyListeners();
    if (event.action == 'connect' &&
        _status == ConnectionStatus.disconnected &&
        _servers.isNotEmpty) {
      unawaited(connect());
    }
  }

  // ------------------------------------------------------- subscriptions

  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${Random().nextInt(1 << 20).toRadixString(36)}';

  /// This installation's device id, sent as `X-Hwid` by the Happ header
  /// preset. One per installation: a fresh id on every fetch would look
  /// like a new device each time.
  String get deviceId {
    var id = settings.deviceId.trim();
    if (id.isEmpty) {
      final random = Random.secure();
      id = List.generate(
        16,
        (_) => random.nextInt(16).toRadixString(16),
      ).join();
      settings.update((s) => s.deviceId = id);
    }
    return id;
  }

  /// Headers sent for [sub]. A value of `auto` is replaced with the public
  /// IP the provider will see (the exit node while connected), and dropped
  /// while that is unknown.
  Map<String, String> _requestHeaders(Subscription sub) {
    final publicIp = isConnected ? (exitIp ?? userGeo?.ip) : userGeo?.ip;
    return {
      for (final entry in sanitizeRequestHeaders(sub.headers).entries)
        if (entry.value.trim().toLowerCase() != 'auto')
          entry.key: entry.value
        else if (publicIp != null && publicIp.isNotEmpty)
          entry.key: publicIp,
    };
  }

  Future<HttpResult> _fetch(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    // Try through the tunnel first when connected (the panel may be blocked locally).
    final ports = [if (isConnected) settings.httpPort, null];
    Object? lastError;
    for (final port in ports) {
      try {
        final r = await httpGet(
          uri,
          proxyPort: port,
          timeout: const Duration(seconds: 25),
          headers: headers,
        );
        if (r.statusCode == 200) return r;
        lastError = HttpException('HTTP ${r.statusCode}', uri: uri);
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? const HttpException('Request failed');
  }

  Future<ImportResult> addSubscription(
    String url, {
    String? name,
    Map<String, String> headers = const {},
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        !uri.hasScheme ||
        !(uri.scheme == 'http' || uri.scheme == 'https')) {
      throw const FormatException('Enter an http(s) subscription URL');
    }
    final sub = Subscription(
      id: _newId(),
      name: name?.trim().isNotEmpty == true ? name!.trim() : uri.host,
      url: url.trim(),
      headers: sanitizeRequestHeaders(headers),
    );
    final r = await _refresh(sub, userNamed: name?.trim().isNotEmpty == true);
    _subscriptions = [..._subscriptions, sub];
    _persist();
    notifyListeners();
    return r;
  }

  /// Changes the name, URL and request headers of a subscription. Returns
  /// the first problem with the new values, or null once saved; the
  /// subscription itself is not refetched (see [updateSubscription]).
  String? updateSubscriptionSettings(
    String id, {
    required String name,
    required String url,
    Map<String, String> headers = const {},
  }) {
    final sub = subscriptionById(id);
    if (sub == null) return 'The subscription no longer exists';
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) return 'Enter a name';
    final trimmedUrl = url.trim();
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null ||
        !uri.hasScheme ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return 'Enter an http(s) subscription URL';
    }
    sub.name = trimmedName;
    sub.url = trimmedUrl;
    sub.headers
      ..clear()
      ..addAll(sanitizeRequestHeaders(headers));
    _persist();
    notifyListeners();
    return null;
  }

  Future<ImportResult> _refresh(
    Subscription sub, {
    bool userNamed = true,
  }) async {
    final res = await _fetch(Uri.parse(sub.url), headers: _requestHeaders(sub));
    final meta = parseSubscriptionHeaders((h) => res.headers.value(h));
    final parsed = parseProfiles(res.text, subscriptionId: sub.id);
    if (parsed.servers.isEmpty) {
      throw FormatException(
        parsed.skipped.isNotEmpty
            ? 'No usable servers (${parsed.skipped.first})'
            : 'The subscription returned no servers',
      );
    }
    if (!userNamed && meta.title != null && meta.title!.isNotEmpty) {
      sub.name = meta.title!;
    }
    sub
      ..updatedAt = DateTime.now()
      ..updateIntervalHours =
          meta.updateIntervalHours ?? sub.updateIntervalHours
      ..upload = meta.upload
      ..download = meta.download
      ..total = meta.total
      ..expire = meta.expire
      ..lastError = null;

    // Keep per-server user state across updates.
    final old = {for (final s in _servers) s.id: s};
    final fresh = [
      for (final s in parsed.servers)
        old[s.id] == null
            ? s
            : Server(
                id: s.id,
                name: s.name,
                kind: s.kind,
                config: s.config,
                subscriptionId: s.subscriptionId,
                raw: s.raw,
                pingMs: old[s.id]!.pingMs,
                pingFailed: old[s.id]!.pingFailed,
                favorite: old[s.id]!.favorite,
                exitGeo: old[s.id]!.exitGeo,
              ),
    ];
    final firstIndex = _servers.indexWhere((s) => s.subscriptionId == sub.id);
    final others = _servers.where((s) => s.subscriptionId != sub.id).toList();
    final at = firstIndex < 0
        ? others.length
        : firstIndex.clamp(0, others.length);
    _servers = [...others.sublist(0, at), ...fresh, ...others.sublist(at)];
    if (_selectedId == null ||
        (_selectedId != autoServerId && byId(_selectedId!) == null)) {
      _selectedId = autoServerId;
    }
    logs.log(
      LogLevel.info,
      'subscription',
      '${sub.name}: ${fresh.length} servers${parsed.skipped.isEmpty ? '' : ', ${parsed.skipped.length} skipped'}',
    );
    for (final s in parsed.skipped.take(5)) {
      logs.log(LogLevel.warning, 'subscription', s);
    }
    return ImportResult(fresh.length, parsed.skipped);
  }

  Future<void> updateSubscription(String id) async {
    final sub = subscriptionById(id);
    if (sub == null) return;
    try {
      await _refresh(sub, userNamed: true);
    } catch (e) {
      sub.lastError = '$e';
      logs.log(LogLevel.error, 'subscription', '${sub.name}: $e');
      _say('Could not update ${sub.name}: $e');
    }
    _persist();
    notifyListeners();
  }

  /// Updates every subscription (toolbar button).
  Future<void> updateSubscriptions() async {
    if (updatingSubscriptions) return;
    if (_subscriptions.isEmpty) {
      _say('No subscriptions yet — add one with the + button');
      return;
    }
    updatingSubscriptions = true;
    notifyListeners();
    for (final s in [..._subscriptions]) {
      await updateSubscription(s.id);
    }
    updatingSubscriptions = false;
    notifyListeners();
  }

  Future<void> _updateDueSubscriptions() async {
    final due = _subscriptions.where((s) => s.isDue).toList();
    if (due.isEmpty) return;
    updatingSubscriptions = true;
    notifyListeners();
    for (final s in due) {
      await updateSubscription(s.id);
    }
    updatingSubscriptions = false;
    notifyListeners();
  }

  Future<void> removeSubscription(String id) async {
    final removingSelected = selected?.subscriptionId == id;
    if (removingSelected && _status != ConnectionStatus.disconnected) {
      await disconnect();
    }
    _subscriptions = _subscriptions.where((s) => s.id != id).toList();
    _servers = _servers.where((s) => s.subscriptionId != id).toList();
    if (_servers.isEmpty) {
      _selectedId = null;
    } else if (removingSelected && !isAutoSelected) {
      _selectedId = autoServerId;
    }
    _persist();
    notifyListeners();
    _syncTray();
  }

  void renameSubscription(String id, String name) {
    final sub = subscriptionById(id);
    if (sub == null || name.trim().isEmpty) return;
    sub.name = name.trim();
    _persist();
    notifyListeners();
  }

  /// Imports share links or Xray JSON pasted by the user as manual servers.
  ImportResult importText(String text) {
    final parsed = parseProfiles(text);
    if (parsed.servers.isEmpty) return ImportResult(0, parsed.skipped);
    final existing = _servers.map((s) => s.id).toSet();
    var added = 0;
    final fresh = <Server>[];
    for (final s in parsed.servers) {
      // Manual ids are content-based; make re-imports of identical names unique.
      var server = s;
      if (existing.contains(s.id)) {
        server = Server(
          id: '${s.id}-${_newId()}',
          name: s.name,
          kind: s.kind,
          config: s.config,
          raw: s.raw,
        );
      }
      fresh.add(server);
      added++;
    }
    _servers = [..._servers, ...fresh];
    _selectedId ??= autoServerId;
    logs.log(
      LogLevel.info,
      'import',
      'added $added server${added == 1 ? '' : 's'}',
    );
    _persist();
    notifyListeners();
    return ImportResult(added, parsed.skipped);
  }

  // -------------------------------------------------------------- servers

  void _replace(String id, Server Function(Server) f) {
    _servers = [for (final s in _servers) s.id == id ? f(s) : s];
    _persist();
    notifyListeners();
  }

  void toggleFavorite(String id) =>
      _replace(id, (s) => s.copyWith(favorite: !s.favorite));

  /// Replaces a server's config with hand-edited JSON. Throws on invalid input.
  Future<void> updateServerConfig(String id, String json) async {
    final decoded = jsonDecode(json);
    if (decoded is! Map) throw const FormatException('Expected a JSON object');
    final server = byId(id);
    if (server == null) return;
    final config = decoded.cast<String, dynamic>();
    if (server.kind == ServerKind.json && config['outbounds'] is! List) {
      throw const FormatException('A full config needs an "outbounds" array');
    }
    if (server.kind == ServerKind.link && config['protocol'] is! String) {
      throw const FormatException('An outbound needs a "protocol"');
    }
    _replace(id, (s) => s.copyWith(config: config, edited: true));
    if (isConnected && selected?.id == id) await reconnect();
  }

  Future<void> deleteServer(String id) async {
    if (id == selected?.id && _status != ConnectionStatus.disconnected) {
      await disconnect();
    }
    _servers = _servers.where((s) => s.id != id).toList();
    if (_servers.isEmpty) {
      _selectedId = null;
    } else if (_selectedId == id) {
      _selectedId = autoServerId;
    }
    _persist();
    notifyListeners();
    _syncTray();
  }

  LatencyTester? _latencyTester;
  bool stoppingLatency = false;

  Future<void> stopLatency() async {
    if (!testingLatency || stoppingLatency) return;
    final tester = _latencyTester;
    stoppingLatency = true;
    notifyListeners();
    if (tester == null) return;
    try {
      await tester.close();
    } finally {
      stoppingLatency = false;
      if (!_closing) notifyListeners();
    }
  }

  bool _closing = false;

  /// Tests real requests through each profile, including its proxy chain.
  Future<void> testLatency([List<String>? ids]) async {
    if (_closing || testingLatency || stoppingLatency || _servers.isEmpty) {
      return;
    }
    final androidCore = _core is AndroidXrayCore ? _core : null;
    final probePaths = paths;
    if (androidCore == null &&
        (probePaths == null || !File(probePaths.xrayBinary).existsSync())) {
      _say('Install Xray-core before testing latency');
      return;
    }
    final targets = _servers
        .where((s) => ids == null || ids.contains(s.id))
        .toList();
    if (targets.isEmpty) return;

    if (androidCore != null) {
      await _testLatencyAndroid(androidCore, targets);
      return;
    }
    if (probePaths == null) return;
    final tester = LatencyTester(
      timeout: Duration(seconds: settings.pingTimeoutSeconds),
      attempts: settings.pingAttempts,
    );
    _latencyTester = tester;
    final concurrency = settings.pingConcurrency;
    latencyCompleted = 0;
    latencyTotal = targets.length;
    _pingStates.clear();
    _pingStates.addEntries(
      targets.map((s) => MapEntry(s.id, PingStatus.queued)),
    );
    testingLatency = true;
    watchdog.pause();
    notifyListeners();
    var failed = 0;
    void recordResult(Server target, int? ms, Object? error) {
      if (_closing || tester.isCancelled) return;
      if (ms == null) {
        failed++;
        if (error != null) {
          logs.log(LogLevel.warning, 'latency', '${target.name}: $error');
        }
      }
      _servers = [
        for (final s in _servers)
          if (s.id == target.id && identical(s.config, target.config))
            s.copyWith(
              pingMs: ms,
              clearPing: ms == null,
              pingFailed: ms == null,
            )
          else
            s,
      ];
      _pingStates.remove(target.id);
      latencyCompleted++;
      notifyListeners();
    }

    try {
      final linkTargets = [
        for (final t in targets)
          if (t.kind == ServerKind.link) t,
      ];
      final useBatch = linkTargets.length >= 8;
      final isolatedTargets = [
        for (final t in targets)
          if (!useBatch || t.kind != ServerKind.link) t,
      ];

      // For large share-link lists, batch up to 16 single-outbound profiles
      // per shared Xray process to avoid spawning dozens of subprocesses.
      if (useBatch) {
        const batchSize = 16;
        for (var i = 0; i < linkTargets.length; i += batchSize) {
          if (_closing || tester.isCancelled) break;
          final chunk = linkTargets.sublist(
            i,
            (i + batchSize).clamp(0, linkTargets.length),
          );
          await tester.probeBatch(
            chunk,
            probePaths,
            concurrency: concurrency,
            onStart: (s) {
              if (_closing || tester.isCancelled) return;
              _pingStates[s.id] = PingStatus.testing;
              notifyListeners();
            },
            onResult: recordResult,
          );
        }
      }

      if (isolatedTargets.isNotEmpty && !_closing && !tester.isCancelled) {
        await runPool<void>([
          for (final target in isolatedTargets)
            () async {
              if (_closing || tester.isCancelled) return;
              _pingStates[target.id] = PingStatus.testing;
              notifyListeners();
              try {
                final ms = await tester.probe(target, probePaths);
                recordResult(target, ms, null);
              } catch (error) {
                recordResult(target, null, error);
              }
            },
        ], concurrency: concurrency);
      }
      final cancelled = tester.isCancelled;
      if (!_closing) {
        logs.log(
          LogLevel.info,
          'latency',
          cancelled
              ? 'Stopped ping checks: $latencyCompleted of $latencyTotal completed'
              : 'Tested ${targets.length} profiles through Xray, $failed failed',
        );
        _persist();
      }
      if (!_closing && !cancelled) {
        await _maybeSwitchAutoAfterLatency();
      }
    } finally {
      await tester.close();
      _latencyTester = null;
      testingLatency = false;
      _pingStates.clear();
      watchdog.resume();
      if (!_closing) notifyListeners();
    }
  }

  Future<void> _maybeSwitchAutoAfterLatency() async {
    if (_closing || !isAutoSelected || !isConnected) return;
    final best = fastestServer;
    if (best == null || best.pingMs == null || best.id == _connectedServerId) {
      return;
    }
    final current = _connectedServerId == null ? null : byId(_connectedServerId!);
    final strictlyBetter =
        current == null ||
        current.pingFailed ||
        current.pingMs == null ||
        best.pingMs! < current.pingMs!;
    if (!strictlyBetter) return;
    logs.log(
      LogLevel.info,
      'auto',
      'Auto switching to faster server ${best.shortName} (${best.pingMs} ms)',
    );
    await reconnect();
  }

  Future<void> _testLatencyAndroid(
    AndroidXrayCore androidCore,
    List<Server> targets,
  ) async {
    latencyCompleted = 0;
    latencyTotal = targets.length;
    _pingStates.clear();
    _pingStates.addEntries(
      targets.map((s) => MapEntry(s.id, PingStatus.queued)),
    );
    testingLatency = true;
    watchdog.pause();
    notifyListeners();
    var failed = 0;
    try {
      const chunkSize = AndroidXrayCore.maxPingBatchSize;
      for (var i = 0; i < targets.length; i += chunkSize) {
        if (_closing || stoppingLatency) break;
        final chunk = targets.sublist(
          i,
          (i + chunkSize).clamp(0, targets.length),
        );
        for (final s in chunk) {
          _pingStates[s.id] = PingStatus.testing;
        }
        notifyListeners();
        try {
          final results = await androidCore.pingBatch(
            chunk,
            timeoutSeconds: settings.pingTimeoutSeconds,
          );
          if (_closing) return;
          for (var j = 0; j < chunk.length; j++) {
            final target = chunk[j];
            final r = j < results.length
                ? results[j]
                : const AndroidPingResult(ok: false, error: 'No result');
            final ms = r.ok ? r.delayMs : null;
            if (ms == null) {
              failed++;
              if (r.error.isNotEmpty) {
                logs.log(LogLevel.warning, 'latency', '${target.name}: ${r.error}');
              }
            }
            _servers = [
              for (final s in _servers)
                if (s.id == target.id && identical(s.config, target.config))
                  s.copyWith(
                    pingMs: ms,
                    clearPing: ms == null,
                    pingFailed: ms == null,
                  )
                else
                  s,
            ];
            _pingStates.remove(target.id);
            latencyCompleted++;
          }
        } catch (error) {
          for (final target in chunk) {
            failed++;
            logs.log(LogLevel.warning, 'latency', '${target.name}: $error');
            _pingStates.remove(target.id);
            latencyCompleted++;
          }
        }
        notifyListeners();
      }
      final cancelled = stoppingLatency;
      if (!_closing) {
        logs.log(
          LogLevel.info,
          'latency',
          'Tested ${targets.length} profiles via libXray, $failed failed',
        );
        _persist();
      }
      if (!_closing && !cancelled) {
        await _maybeSwitchAutoAfterLatency();
      }
    } finally {
      testingLatency = false;
      stoppingLatency = false;
      _pingStates.clear();
      watchdog.resume();
      if (!_closing) notifyListeners();
    }
  }

  /// Whether the Linux `xray` binary currently has `CAP_NET_ADMIN` +
  /// `CAP_NET_BIND_SERVICE` file capabilities for rootless TUN mode.
  bool linuxTunCapsGranted = false;

  /// True while waiting for the Linux `pkexec` password prompt to complete.
  bool grantingLinuxTunCaps = false;

  /// Re-checks `getcap` and `rp_filter` readiness for Linux rootless TUN mode.
  Future<void> refreshLinuxTunCaps() async {
    if (kIsWeb || !Platform.isLinux || paths == null) return;
    final ready = await LinuxTunCaps.isTunReady(paths!.xrayBinary);
    if (ready != linuxTunCapsGranted) {
      linuxTunCapsGranted = ready;
      if (!_closing) notifyListeners();
    }
  }

  /// Grants TUN capabilities to the Linux `xray` binary via `pkexec setcap`
  /// (triggers the desktop password prompt). Returns true if capabilities are
  /// granted and verified.
  Future<bool> grantLinuxTunCaps() async {
    if (kIsWeb || !Platform.isLinux || paths == null) return false;
    if (grantingLinuxTunCaps) return false;
    grantingLinuxTunCaps = true;
    notifyListeners();
    try {
      if (installer != null && !installer!.isInstalled) {
        await installer!.seedFromBundle();
      }
      if (installer != null && !installer!.isInstalled) {
        await installCore();
      }
      final res = await LinuxTunCaps.grantCapabilities(paths!.xrayBinary);
      linuxTunCapsGranted = res.ok;
      switch (res.outcome) {
        case LinuxCapsOutcome.granted:
          logs.log(
            LogLevel.info,
            'tun',
            'granted Linux TUN capabilities (${LinuxTunCaps.requiredCapSpec})',
          );
          _say('TUN permissions granted');
        case LinuxCapsOutcome.cancelled:
          logs.log(LogLevel.warning, 'tun', 'TUN permission prompt cancelled');
          _say(res.message ?? 'Password prompt cancelled');
        case LinuxCapsOutcome.failed:
          logs.log(
            LogLevel.error,
            'tun',
            'failed to grant TUN capabilities: ${res.message}',
          );
          _say(res.message ?? 'Could not grant TUN permissions');
      }
      return res.ok;
    } finally {
      grantingLinuxTunCaps = false;
      if (!_closing) notifyListeners();
    }
  }

  /// Newer desktop GitHub Release when available, null otherwise.
  AppRelease? availableUpdate;
  bool checkingAppUpdate = false;

  /// True when a newer desktop release is available and has not been dismissed.
  bool get showUpdateNotice =>
      availableUpdate != null &&
      settings.dismissedUpdateTag != availableUpdate!.tag;

  /// Checks GitHub Releases for a newer desktop version of Rentgen.
  Future<String> checkAppUpdate({bool silent = false}) async {
    if (checkingAppUpdate) return 'Already checking for updates';
    checkingAppUpdate = true;
    if (!silent && !_closing) notifyListeners();
    try {
      final latest = await (_checkUpdateFn ?? AppUpdater.fetchLatest)(
        proxyPort: _downloadProxy,
      );
      if (latest != null &&
          AppUpdater.isNewer(latest.version, AppUpdater.currentVersion)) {
        availableUpdate = latest;
        if (!silent && settings.dismissedUpdateTag == latest.tag) {
          settings.update((s) => s.dismissedUpdateTag = '');
        }
        logs.log(
          LogLevel.info,
          'update',
          'new Rentgen release available: ${latest.tag}',
        );
        return 'Update available: ${latest.tag}';
      }
      availableUpdate = null;
      return 'Rentgen v${AppUpdater.currentVersion} is up to date';
    } catch (e) {
      if (!silent) {
        logs.log(LogLevel.warning, 'update', 'app update check failed: $e');
      }
      return 'Could not check for updates';
    } finally {
      checkingAppUpdate = false;
      if (!_closing) notifyListeners();
    }
  }

  /// Opens the newest release page in the user's browser.
  Future<void> openAvailableUpdate() async {
    final url = availableUpdate?.htmlUrl ?? AppUpdater.releasesPageUrl;
    final ok = await (_openUrlFn ?? AppUpdater.openUrl)(url);
    if (!ok) {
      _say('Open $url in your browser');
    }
  }

  /// Hides the sidebar update notice until an even newer release is published.
  void dismissAvailableUpdate() {
    final tag = availableUpdate?.tag;
    if (tag == null) return;
    settings.update((s) => s.dismissedUpdateTag = tag);
    notifyListeners();
  }

  // ----------------------------------------------------------------- core

  int? get _downloadProxy => isConnected ? settings.httpPort : null;

  Future<void> installCore() async {
    final inst = installer;
    if (inst == null || coreInstallProgress != null) return;
    coreInstallProgress = 0;
    notifyListeners();
    try {
      final release = await inst.latestRelease(proxyPort: _downloadProxy);
      logs.log(
        LogLevel.info,
        'core',
        'downloading Xray-core ${release.version}',
      );
      await inst.install(
        release,
        proxyPort: _downloadProxy,
        onProgress: (p) {
          coreInstallProgress = p;
          notifyListeners();
        },
      );
      coreVersion = await inst.installedVersion();
      await refreshLinuxTunCaps();
      logs.log(LogLevel.info, 'core', 'installed Xray-core $coreVersion');
      _say('Xray-core $coreVersion installed');
    } catch (e) {
      logs.log(LogLevel.error, 'core', 'install failed: $e');
      _say('Could not install Xray-core: $e');
    } finally {
      coreInstallProgress = null;
      notifyListeners();
    }
  }

  /// Checks GitHub for a newer core and installs it. Returns a status message.
  Future<String> checkCoreUpdate() async {
    final inst = installer;
    if (inst == null) return 'Not available';
    try {
      final release = await inst.latestRelease(proxyPort: _downloadProxy);
      if (coreVersion == release.version) {
        return 'Xray-core $coreVersion is up to date';
      }
      final wasConnected = isConnected;
      await installCore();
      if (wasConnected) await reconnect();
      return 'Updated to Xray-core ${release.version}';
    } catch (e) {
      return 'Update check failed: $e';
    }
  }

  Future<void> updateGeoFiles() async {
    final inst = installer;
    if (inst == null || updatingGeo) return;
    updatingGeo = true;
    notifyListeners();
    try {
      await inst.updateGeoFiles(proxyPort: _downloadProxy);
      logs.log(LogLevel.info, 'core', 'geo files updated');
      _say('Geo files updated');
      if (isConnected) await reconnect();
    } catch (e) {
      logs.log(LogLevel.error, 'core', 'geo update failed: $e');
      _say('Could not update geo files: $e');
    } finally {
      updatingGeo = false;
      notifyListeners();
    }
  }

  // ------------------------------------------------------------- persist

  StoredState _snapshot() => StoredState(
    subscriptions: _subscriptions,
    servers: _servers,
    selectedId: _selectedId,
    userGeo: userGeo,
  );

  void _persist() {
    _storage.save(_snapshot);
    _scheduleAndroidWidgetSync(includeConfigs: true);
  }

  @override
  void dispose() {
    _closing = true;
    unawaited(_latencyTester?.close());
    _clock?.cancel();
    _settingsDebounce?.cancel();
    _widgetSyncTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    settings.removeListener(_onSettingsChanged);
    watchdog.removeListener(notifyListeners);
    watchdog.dispose();
    _core.dispose();
    logs.dispose();
    settings.dispose();
    trafficNotifier.dispose();
    coreActivityNotifier.dispose();
    clockTickNotifier.dispose();
    _messages.close();
    super.dispose();
  }
}
