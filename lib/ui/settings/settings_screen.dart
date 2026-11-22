import 'package:material_ui/material_ui.dart';

import '../../state/app_controller.dart';
import '../../state/settings.dart';
import '../../theme/tokens.dart';
import '../widgets/controls.dart';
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
  const _Section(this.title, this.rows);
  final String title;
  final List<_Row> rows;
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

  void _setMode(ConnectionMode m) {
    if (m == ConnectionMode.tun) {
      showToast(
        context,
        'TUN mode needs a privileged helper — not available yet',
      );
      return;
    }
    s.update((s) => s.mode = m);
  }

  bool _inRange(String value, int min, int max) {
    final number = int.tryParse(value);
    return number != null && number >= min && number <= max;
  }

  List<_Section> _sections() => [
    _Section('CONNECTION', [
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
      _Row(
        'Custom rules',
        description: s.customRuleCount == 0
            ? 'No custom rules'
            : '${s.customRuleCount} rule${s.customRuleCount == 1 ? '' : 's'}',
        SmallButton(
          label: 'Edit rules…',
          onTap: () => showToast(context, 'Rule editor is coming soon'),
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
    ]),
    _Section('CORE', [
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
      _Row(
        'Launch at login',
        AppSwitch(
          label: 'Launch at login',
          value: s.launchAtLogin,
          onChanged: (v) => s.update((s) => s.launchAtLogin = v),
        ),
      ),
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
        'Language',
        PopupSelect<String>(
          values: const ['English'],
          selected: s.language,
          label: (l) => l,
          onChanged: (l) => s.update((s) => s.language = l),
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
                  ? const Center(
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
                        final rows = <List<_Section>>[
                          for (var i = 0; i < sections.length; i += cols)
                            sections.sublist(
                              i,
                              (i + cols).clamp(0, sections.length),
                            ),
                        ];
                        return SingleChildScrollView(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final (ri, row) in rows.indexed) ...[
                                if (ri > 0) const SizedBox(height: gap),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (var i = 0; i < cols; i++) ...[
                                      if (i > 0) const SizedBox(width: gap),
                                      Expanded(
                                        child: i < row.length
                                            ? _Card(section: row[i])
                                            : const SizedBox(),
                                      ),
                                    ],
                                  ],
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
              style: const TextStyle(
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
              decoration: const BoxDecoration(
                border: Border(
                  top: BorderSide(color: AppColors2.toolbarBorder),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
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
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.label,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  r.control,
                ],
              ),
            ),
        ],
      ),
    );
  }
}
