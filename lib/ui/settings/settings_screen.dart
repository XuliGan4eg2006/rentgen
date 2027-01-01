import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_updater.dart';
import '../../core/latency.dart';
import '../../core/system_proxy.dart';
import '../../models/server_sort.dart';
import '../../state/app_controller.dart';
import '../../state/settings.dart';
import '../../theme/tokens.dart';
import '../widgets/controls.dart';
import '../widgets/routing_rules_dialog.dart';
import '../widgets/split_tunnel_dialog.dart';
import '../widgets/toast.dart';
import '../widgets/toolbar.dart';

class _Row {
  const _Row(this.title, this.control, {this.description});
  final String title;
  final String? description;
  final Widget control;

  bool matches(String q) =>
      q.isEmpty ||
      title.toLowerCase().contains(q) ||
      (description?.toLowerCase().contains(q) ?? false);
}

class _Section {
  const _Section(this.title, this.rows, {this.pinnedColumn});
  final String title;
  final List<_Row> rows;
  final int? pinnedColumn;
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.app});
  final AppController app;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _query = '';
  bool _checkingCore = false;

  SettingsStore get s => widget.app.settings;

  String _ago(DateTime? t) {
    if (t == null) return 'never updated';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'updated just now';
    if (d.inHours < 1) return 'updated ${d.inMinutes} min ago';
    if (d.inDays < 1) return 'updated ${d.inHours} h ago';
    return 'updated ${d.inDays} day${d.inDays == 1 ? '' : 's'} ago';
  }

  bool _validPort(String v, int other) {
    final n = int.tryParse(v);
    return n != null && n >= 1 && n <= 65535 && n != other;
  }

  AppController get app => widget.app;

  Future<void> _checkCore() async {
    if (app.coreVersion == null) {
      await app.installCore();
      return;
    }
    setState(() => _checkingCore = true);
    final msg = await app.checkCoreUpdate();
    if (!mounted) return;
    setState(() => _checkingCore = false);
    showToast(context, msg);
  }

  Future<void> _checkAppUpdate() async {
    if (app.availableUpdate != null) {
      await app.openAvailableUpdate();
      return;
    }
    final msg = await app.checkAppUpdate();
    if (!mounted) return;
    showToast(context, msg);
  }

  void _setMode(ConnectionMode m) {
    s.update((s) => s.mode = m);
    if (m == ConnectionMode.tun) {
      if (!kIsWeb && Platform.isLinux) {
        if (!app.linuxTunCapsGranted) {
          showToast(
            context,
            'TUN mode needs CAP_NET_ADMIN — click Grant caps or connect to enter your password',
          );
        }
      } else if (!kIsWeb && Platform.isWindows) {
        showToast(
          context,
          'Windows TUN uses Wintun — run Rentgen as Administrator to create the TUN adapter',
        );
      } else {
        showToast(
          context,
          'Native TUN uses macOS VPN extension (requires signed build — see docs/native-vpn.md)',
        );
      }
    }
  }

  bool _inRange(String value, int min, int max) {
    final number = int.tryParse(value);
    return number != null && number >= min && number <= max;
  }

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;
  bool get _isIOS => !kIsWeb && Platform.isIOS;
  bool get _isMobile => _isAndroid || _isIOS;

  List<_Section> _sections() => [
    _Section('CONNECTION', [
      if (_isMobile)
        _Row(
          'Mode',
          Text(
            _isIOS ? 'iOS VPN' : 'Android VPN',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: AppColors.primary,
            ),
          ),
          description: _isIOS
              ? 'Routes all device apps through iOS NetworkExtension + libXray'
              : 'Routes all device apps through Android VpnService + libXray',
        )
      else
        _Row(
          'Mode',
          description:
              'TUN routes all apps; proxy only apps that respect system settings',
          Segmented<ConnectionMode>(
            values: ConnectionMode.values,
            selected: s.mode,
            label: (m) => m.label,
            onChanged: _setMode,
          ),
        ),
      if (!kIsWeb && Platform.isLinux)
        _Row(
          'TUN permissions',
          description: app.linuxTunCapsGranted
              ? 'CAP_NET_ADMIN & routing ready — TUN mode works without root'
              : 'Grant CAP_NET_ADMIN & configure rp_filter for TUN mode (asks for password)',
          SmallButton(
            label: app.grantingLinuxTunCaps
                ? 'Authorizing…'
                : (app.linuxTunCapsGranted ? 'Granted ✓' : 'Grant caps'),
            busy: app.grantingLinuxTunCaps,
            onTap: app.grantingLinuxTunCaps ? null : app.grantLinuxTunCaps,
          ),
        ),
      _Row(
        'Connect on launch',
        AppSwitch(
          label: 'Connect on launch',
          value: s.connectOnLaunch,
          onChanged: (v) => s.update((s) => s.connectOnLaunch = v),
        ),
      ),
      _Row(
        'Reconnect automatically',
        description: 'After sleep or network change',
        AppSwitch(
          label: 'Reconnect automatically',
          value: s.reconnectAutomatically,
          onChanged: (v) => s.update((s) => s.reconnectAutomatically = v),
        ),
      ),
    ]),
    _Section('PING', [
      _Row(
        'Parallel pingers',
        description: '1–32 configs at once. Changes apply to the next run.',
        AppTextField(
          value: '${s.pingConcurrency}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 32),
          onCommit: (v) => s.update((s) => s.pingConcurrency = int.parse(v)),
        ),
      ),
      _Row(
        'Timeout (seconds)',
        description: '1–60 seconds per request or core startup.',
        AppTextField(
          value: '${s.pingTimeoutSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 60),
          onCommit: (v) => s.update((s) => s.pingTimeoutSeconds = int.parse(v)),
        ),
      ),
      _Row(
        'Attempts per config',
        description: '1–10 requests. Keeps the fastest successful result.',
        AppTextField(
          value: '${s.pingAttempts}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 10),
          onCommit: (v) => s.update((s) => s.pingAttempts = int.parse(v)),
        ),
      ),
    ]),
    _Section('WATCHDOG', [
      _Row(
        'Watch the connection',
        description: s.watchdogEnabled
            ? app.watchdog.snapshot.summary(enabled: true)
            : 'Periodically probe the tunnel and swap out a dead config',
        AppSwitch(
          label: 'Watch the connection',
          value: s.watchdogEnabled,
          onChanged: (v) => s.update((s) => s.watchdogEnabled = v),
        ),
      ),
      _Row(
        'Health check',
        description: s.watchdogEnabled
            ? 'Next check: ${app.watchdog.snapshot.nextCheckLabel(DateTime.now(), enabled: true)}'
            : 'Enable the watchdog to run periodic health checks',
        SmallButton(
          label: app.watchdog.busy ? 'Checking…' : 'Check now',
          busy: app.watchdog.busy,
          onTap: s.watchdogEnabled ? app.checkWatchdogNow : null,
        ),
      ),
      _Row(
        'Check interval (seconds)',
        description: '5–3600 seconds between checks.',
        AppTextField(
          value: '${s.watchdogIntervalSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 5, 3600),
          onCommit: (v) =>
              s.update((s) => s.watchdogIntervalSeconds = int.parse(v)),
        ),
      ),
      _Row(
        'Proxy check URL',
        description: 'URL fetched through the running proxy',
        AppTextField(
          value: s.watchdogProxyUrl,
          validator: isValidProbeUrl,
          onCommit: (v) => s.update((s) => s.watchdogProxyUrl = v),
        ),
      ),
      _Row(
        'Check direct connection too',
        description: 'Also probe without the proxy to detect local outages',
        AppSwitch(
          label: 'Check direct connection too',
          value: s.watchdogCheckInternet,
          onChanged: (v) => s.update((s) => s.watchdogCheckInternet = v),
        ),
      ),
      _Row(
        'Direct check URL',
        description: 'URL fetched directly without the proxy',
        AppTextField(
          value: s.watchdogInternetUrl,
          validator: isValidProbeUrl,
          onCommit: (v) => s.update((s) => s.watchdogInternetUrl = v),
        ),
      ),
      _Row(
        'Check timeout (seconds)',
        description: '1–60 seconds per probe request.',
        AppTextField(
          value: '${s.watchdogTimeoutSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 60),
          onCommit: (v) =>
              s.update((s) => s.watchdogTimeoutSeconds = int.parse(v)),
        ),
      ),
      _Row(
        'Failures before acting',
        description: '1–20 consecutive failed checks before declaring dead.',
        AppTextField(
          value: '${s.watchdogFailures}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 20),
          onCommit: (v) => s.update((s) => s.watchdogFailures = int.parse(v)),
        ),
      ),
      _Row(
        'Switch to a working config',
        description:
            'Probe other servers and reconnect to the first working one',
        AppSwitch(
          label: 'Switch to a working config',
          value: s.watchdogAutoSwitch,
          onChanged: (v) => s.update((s) => s.watchdogAutoSwitch = v),
        ),
      ),
      _Row(
        'Pre-check other configs',
        description:
            'Test other servers in the background, so a dead one is swapped '
            'for a server known to work without waiting for a probe',
        AppSwitch(
          label: 'Pre-check other configs',
          value: s.watchdogHotSwap,
          onChanged: (v) => s.update((s) => s.watchdogHotSwap = v),
        ),
      ),
      _Row(
        'Pre-check interval (seconds)',
        description: '60–86400 seconds between background checks.',
        AppTextField(
          value: '${s.watchdogHotSwapIntervalSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 60, 86400),
          onCommit: (v) =>
              s.update((s) => s.watchdogHotSwapIntervalSeconds = int.parse(v)),
        ),
      ),
      _Row(
        'Only switch while direct link works',
        description: 'Leave the current server alone if local internet is down',
        AppSwitch(
          label: 'Only switch while direct link works',
          value: s.watchdogRequireInternet,
          onChanged: (v) => s.update((s) => s.watchdogRequireInternet = v),
        ),
      ),
      _Row(
        'Cooldown between switches (seconds)',
        description: '0–3600 seconds to wait before switching again.',
        AppTextField(
          value: '${s.watchdogCooldownSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 0, 3600),
          onCommit: (v) =>
              s.update((s) => s.watchdogCooldownSeconds = int.parse(v)),
        ),
      ),
      _Row(
        'Configs tried per switch',
        description: 'Max servers probed per switch (0 = all).',
        AppTextField(
          value: '${s.watchdogCandidates}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 0, 1000),
          onCommit: (v) => s.update((s) => s.watchdogCandidates = int.parse(v)),
        ),
      ),
    ], pinnedColumn: 0),
    _Section('ROUTING', [
      _Row(
        'Preset',
        PopupSelect<RoutingPreset>(
          values: RoutingPreset.values,
          selected: s.routingPreset,
          label: (p) => p.label,
          onChanged: (p) => s.update((s) => s.routingPreset = p),
        ),
      ),
      _Row(
        'Domain strategy',
        PopupSelect<DomainStrategy>(
          values: DomainStrategy.values,
          selected: s.domainStrategy,
          label: (d) => d.label,
          onChanged: (d) => s.update((s) => s.domainStrategy = d),
        ),
      ),
      _Row(
        'Block ads',
        description: 'geosite:category-ads-all',
        AppSwitch(
          label: 'Block ads',
          value: s.blockAds,
          onChanged: (v) => s.update((s) => s.blockAds = v),
        ),
      ),
      if (app.supportsSplitTunneling)
        _Row(
          'Per-app split tunneling',
          description: switch (s.splitTunnelMode) {
            SplitTunnelMode.all => 'All apps routed through VPN',
            SplitTunnelMode.bypass => s.splitTunnelApps.isEmpty
                ? 'All apps routed through VPN'
                : 'Bypassing ${s.splitTunnelApps.length} app${s.splitTunnelApps.length == 1 ? '' : 's'}',
            SplitTunnelMode.only => s.splitTunnelApps.isEmpty
                ? 'All apps routed through VPN'
                : 'Proxying only ${s.splitTunnelApps.length} app${s.splitTunnelApps.length == 1 ? '' : 's'}',
          },
          SmallButton(
            label: 'Configure…',
            onTap: () => showSplitTunnelDialog(context, app),
          ),
        ),
      _Row(
        'Custom rules',
        description: s.customRuleCount == 0
            ? 'No custom rules'
            : '${s.customRuleCount} active rule${s.customRuleCount == 1 ? '' : 's'}',
        SmallButton(
          label: 'Edit rules…',
          onTap: () => showRoutingRulesDialog(context, s),
        ),
      ),
      _Row(
        'Apply rules to JSON profiles',
        description:
            'Prepend custom rules, AdBlock and bypass preset into subscription JSON configs',
        AppSwitch(
          label: 'Apply rules to JSON profiles',
          value: s.applyRoutingToJsonProfiles,
          onChanged: (v) => s.update((s) => s.applyRoutingToJsonProfiles = v),
        ),
      ),
      _Row(
        'Sniffing route-only',
        description:
            'Match domains for routing without rewriting destination IPs',
        AppSwitch(
          label: 'Sniffing route-only',
          value: s.sniffingRouteOnly,
          onChanged: (v) => s.update((s) => s.sniffingRouteOnly = v),
        ),
      ),
    ]),
    _Section('DNS', [
      _Row(
        'Remote DNS',
        description: 'Resolved through the proxy',
        AppTextField(
          value: s.remoteDns,
          validator: (v) => v.isNotEmpty,
          onCommit: (v) => s.update((s) => s.remoteDns = v),
        ),
      ),
      _Row(
        'Direct DNS',
        description: 'For direct routes',
        AppTextField(
          value: s.directDns,
          validator: (v) => v.isNotEmpty,
          onCommit: (v) => s.update((s) => s.directDns = v),
        ),
      ),
      _Row(
        'FakeDNS',
        description: 'Faster first connection in TUN mode',
        AppSwitch(
          label: 'FakeDNS',
          value: s.fakeDns,
          onChanged: (v) => s.update((s) => s.fakeDns = v),
        ),
      ),
    ]),
    _Section('LOCAL PROXY', [
      _Row(
        'SOCKS port',
        AppTextField(
          width: 90,
          numeric: true,
          value: '${s.socksPort}',
          validator: (v) => _validPort(v, s.httpPort),
          onCommit: (v) => s.update((s) => s.socksPort = int.parse(v)),
        ),
      ),
      _Row(
        'HTTP port',
        AppTextField(
          width: 90,
          numeric: true,
          value: '${s.httpPort}',
          validator: (v) => _validPort(v, s.socksPort),
          onCommit: (v) => s.update((s) => s.httpPort = int.parse(v)),
        ),
      ),
      _Row(
        'Allow connections from LAN',
        description: 'Share the proxy with other devices',
        AppSwitch(
          label: 'Allow connections from LAN',
          value: s.allowLan,
          onChanged: (v) => s.update((s) => s.allowLan = v),
        ),
      ),
      if (!_isMobile)
        _Row(
          'Shell proxy export',
          description: 'Copy http_proxy / https_proxy / all_proxy for terminal tools',
          SmallButton(
            label: 'Copy export',
            onTap: () {
              final cmd = SystemProxy.shellExportCommand(
                httpPort: s.httpPort,
                socksPort: s.socksPort,
              );
              Clipboard.setData(ClipboardData(text: cmd));
              showToast(context, 'Copied shell proxy export');
            },
          ),
        ),
    ]),
    _Section('CORE', [
      if (_isMobile)
        _Row(
          'Xray-core',
          Text(
            app.coreVersion != null ? 'v${app.coreVersion}' : 'Bundled',
            style: TextStyle(
              fontSize: 12,
              color: AppColors.onSurfaceVariant,
              fontFeatures: kTabular,
            ),
          ),
          description: 'Embedded libXray with bundled geoip.dat & geosite.dat',
        )
      else ...[
        _Row(
          'Xray-core',
          description: app.coreInstallProgress != null
              ? 'Downloading… ${(app.coreInstallProgress! * 100).round()}%'
              : app.coreVersion != null
              ? 'Installed: ${app.coreVersion}'
              : 'Not installed — downloads automatically on first connect',
          SmallButton(
            label: app.coreVersion == null ? 'Install' : 'Check for updates',
            busy: _checkingCore || app.coreInstallProgress != null,
            onTap: _checkCore,
          ),
        ),
        _Row(
          'Geo files',
          description:
              'geoip.dat, geosite.dat · ${_ago(app.installer?.geoUpdatedAt)}',
          SmallButton(
            label: 'Update',
            busy: app.updatingGeo,
            onTap: app.updateGeoFiles,
          ),
        ),
      ],
      _Row(
        'Log level',
        PopupSelect<CoreLogLevel>(
          values: CoreLogLevel.values,
          selected: s.logLevel,
          label: (l) => l.label,
          onChanged: (l) => s.update((s) => s.logLevel = l),
        ),
      ),
    ]),
    _Section('APP', [
      if (app.supportsDynamicColor)
        _Row(
          'Material dynamic color',
          description:
              'Adapt app colors to your Android wallpaper (off keeps default cyan)',
          AppSwitch(
            label: 'Material dynamic color',
            value: s.dynamicColor,
            onChanged: (v) => s.update((s) => s.dynamicColor = v),
          ),
        ),
      if (!_isMobile)
        _Row(
          'Rentgen version',
          description: app.availableUpdate != null
              ? 'Installed v${AppUpdater.currentVersion} · ${app.availableUpdate!.tag} available'
              : 'Installed v${AppUpdater.currentVersion}',
          SmallButton(
            label: app.availableUpdate != null
                ? 'Open ${app.availableUpdate!.tag}'
                : (app.checkingAppUpdate ? 'Checking…' : 'Check for updates'),
            busy: app.checkingAppUpdate,
            onTap: app.checkingAppUpdate ? null : _checkAppUpdate,
          ),
        ),
      if (!_isMobile)
        _Row(
          'Launch at login',
          AppSwitch(
            label: 'Launch at login',
            value: s.launchAtLogin,
            onChanged: (v) => s.update((s) => s.launchAtLogin = v),
          ),
        ),
      if (!kIsWeb && Platform.isMacOS)
        _Row(
          'Show in menu bar',
          description: 'Quick connect from the menu bar',
          AppSwitch(
            label: 'Show in menu bar',
            value: s.showInMenuBar,
            onChanged: (v) => s.update((s) => s.showInMenuBar = v),
          ),
        ),
      _Row(
        'Default server sort',
        description: 'Initial order in Servers and Home picker',
        PopupSelect<ServerSort>(
          values: ServerSort.values,
          selected: s.defaultServerSort,
          label: (sort) => sort.label,
          onChanged: (sort) => s.update((s) => s.defaultServerSort = sort),
        ),
      ),
      _Row(
        'Language',
        PopupSelect<String>(
          values: const ['English'],
          selected: s.language,
          label: (l) => l,
          onChanged: (l) => s.update((s) => s.language = l),
        ),
      ),
    ]),
    _Section('SUBSCRIPTIONS', [
      _Row(
        'Device ID (X-Hwid)',
        description: 'Used by the Happ header preset. Leave empty to generate.',
        AppTextField(
          value: s.deviceId,
          width: 170,
          validator: SettingsStore.isValidDeviceId,
          onCommit: (v) => s.update((s) => s.deviceId = v.trim().toLowerCase()),
        ),
      ),
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([s, app]),
      builder: (context, _) {
        final q = _query.trim().toLowerCase();
        final sections = [
          for (final sec in _sections())
            if (sec.title.toLowerCase().contains(q) ||
                sec.rows.any((r) => r.matches(q)))
              _Section(
                sec.title,
                sec.title.toLowerCase().contains(q)
                    ? sec.rows
                    : sec.rows.where((r) => r.matches(q)).toList(),
                pinnedColumn: q.isEmpty ? sec.pinnedColumn : null,
              ),
        ];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageToolbar(
              title: 'Settings',
              search: SearchField(
                hint: 'Search settings',
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: sections.isEmpty
                  ? Center(
                      child: Text(
                        'No settings match',
                        style: TextStyle(fontSize: 13, color: AppColors.label),
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, c) {
                        const gap = 16.0, minCol = 420.0;
                        final cols = ((c.maxWidth - 40 + gap) / (minCol + gap))
                            .floor()
                            .clamp(1, 4);
                        final columns = List.generate(
                          cols,
                          (_) => <_Section>[],
                        );
                        final heights = List.filled(cols, 0);
                        for (final sec in sections) {
                          var best = 0;
                          if (sec.pinnedColumn != null &&
                              sec.pinnedColumn! < cols) {
                            best = sec.pinnedColumn!;
                          } else {
                            for (var i = 1; i < cols; i++) {
                              if (heights[i] < heights[best]) best = i;
                            }
                          }
                          columns[best].add(sec);
                          var est = 38;
                          for (final r in sec.rows) {
                            est += r.description == null ? 54 : 62;
                          }
                          heights[best] += est + gap.round();
                        }
                        return SingleChildScrollView(
                          padding: const EdgeInsets.all(20),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (var i = 0; i < cols; i++) ...[
                                if (i > 0) const SizedBox(width: gap),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (final (si, sec)
                                          in columns[i].indexed) ...[
                                        if (si > 0) const SizedBox(height: gap),
                                        _Card(section: sec),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.section});
  final _Section section;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.sidebar,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.sidebarBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: Text(
              section.title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: AppColors.primary,
              ),
            ),
          ),
          for (final r in section.rows)
            Container(
              key: ValueKey(r.title),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: AppColors2.toolbarBorder),
                ),
              ),
              child: LayoutBuilder(
                builder: (context, c) {
                  final labelBlock = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        r.title,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (r.description != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          r.description!,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.label,
                          ),
                        ),
                      ],
                    ],
                  );
                  if (c.maxWidth < 380 && r.control is! AppSwitch) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        labelBlock,
                        const SizedBox(height: 10),
                        r.control,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: labelBlock),
                      const SizedBox(width: 16),
                      r.control,
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
