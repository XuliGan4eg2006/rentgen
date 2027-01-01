import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/server.dart';
import '../../models/server_sort.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../actions.dart';
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/dialogs.dart';
import '../widgets/toast.dart';
import '../widgets/toolbar.dart';
import '../widgets/ping.dart';
import 'server_details.dart';
import 'server_table.dart';

String agoLabel(DateTime? t) {
  if (t == null) return 'never';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}

class ServersScreen extends StatefulWidget {
  const ServersScreen({super.key, required this.app});
  final AppController app;

  @override
  State<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends State<ServersScreen> {
  /// 'all', 'fav', 'manual' or a subscription id.
  String _filter = 'all';
  String _query = '';
  late ServerSort _lastDefault = widget.app.settings.defaultServerSort;
  late ServerSort _sort = _lastDefault;
  String? _inspectedId;

  AppController get app => widget.app;

  Server? get _inspected =>
      (_inspectedId == null ? null : app.byId(_inspectedId!)) ?? app.selected;

  bool _inFilter(Server s, String f) => switch (f) {
    'all' => true,
    'fav' => s.favorite,
    'manual' => s.subscriptionId == null,
    _ => s.subscriptionId == f,
  };

  bool _matches(Server s) {
    if (!_inFilter(s, _filter)) return false;
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return [
      s.name,
      s.countryCode ?? '',
      s.protocol,
      s.transport,
      s.security,
      s.address,
    ].any((f) => f.toLowerCase().contains(q));
  }

  List<String> get _filters => [
    'all',
    'fav',
    for (final sub in app.subscriptions) sub.id,
    if (app.servers.any((s) => s.subscriptionId == null)) 'manual',
  ];

  String _filterLabel(String f) {
    final name = switch (f) {
      'all' => 'All',
      'fav' => 'Favorites',
      'manual' => 'Manual',
      _ => app.subscriptionById(f)?.name ?? '?',
    };
    return '$name · ${app.servers.where((s) => _inFilter(s, f)).length}';
  }

  void copyLink(Server s) {
    final link = s.shareLink;
    if (link == null) {
      showToast(context, 'This ${s.protocol} config has no share-link form');
      return;
    }
    Clipboard.setData(ClipboardData(text: link));
    showToast(context, 'Link for ${s.shortName} copied');
  }

  Future<void> delete(Server s) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete ${s.shortName}?',
      message: s.subscriptionId == null
          ? 'This server will be removed permanently.'
          : 'It will come back the next time ${app.sourceName(s)} is updated.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (ok) await app.deleteServer(s.id);
  }

  Future<void> removeSubscription(Subscription sub) async {
    final count = app.servers.where((s) => s.subscriptionId == sub.id).length;
    final ok = await confirmDialog(
      context,
      title: 'Remove ${sub.name}?',
      message: 'Its $count server${count == 1 ? '' : 's'} will be removed.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (!ok) return;
    if (_filter == sub.id) setState(() => _filter = 'all');
    await app.removeSubscription(sub.id);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([app, app.settings]),
      builder: (context, _) {
        final configured = app.settings.defaultServerSort;
        if (configured != _lastDefault) {
          _lastDefault = configured;
          _sort = configured;
        }
        if (!_filters.contains(_filter)) _filter = 'all';
        final rows = _sort.apply(app.servers.where(_matches));
        final inspected = _inspected;
        final sub = app.subscriptionById(_filter);

        final table = ServerTable(
          app: app,
          rows: rows,
          inspectedId: inspected?.id,
          onInspect: (s) => setState(() => _inspectedId = s.id),
          onActivate: (s) => app.connectTo(s.id),
          onCopyLink: copyLink,
          onShowQr: (s) => showQrDialog(context, s),
          onEdit: (s) => showConfigEditor(context, app, s),
          onDelete: delete,
        );
        final details = inspected == null
            ? null
            : ServerDetails(
                app: app,
                server: inspected,
                onCopyLink: () => copyLink(inspected),
                onShowQr: () => showQrDialog(context, inspected),
                onEdit: () => showConfigEditor(context, app, inspected),
                onDelete: () => delete(inspected),
              );

        final info = sub == null
            ? (app.subscriptions.length == 1
                  ? '${app.subscriptions.first.name} updated ${agoLabel(app.subscriptions.first.updatedAt)}'
                  : '')
            : '${sub.lastError != null ? '⚠ ' : ''}updated ${agoLabel(sub.updatedAt)}';

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageToolbar(
              title: 'Servers',
              search: SearchField(
                hint: 'Search servers',
                onChanged: (v) => setState(() => _query = v),
              ),
              actions: [
                if (app.testingLatency)
                  PingProgress(
                    completed: app.latencyCompleted,
                    total: app.latencyTotal,
                  ),
                ToolbarButton(
                  icon: app.testingLatency ? AppIcons.stop : AppIcons.bolt,
                  tooltip: app.testingLatency
                      ? 'Stop ping checks'
                      : 'Test latency of all servers',
                  busy: app.stoppingLatency,
                  busyEffect: BusyEffect.pulse,
                  onTap: app.testingLatency
                      ? app.stopLatency
                      : (app.servers.isEmpty ? null : app.testLatency),
                ),
                ToolbarButton(
                  icon: AppIcons.refresh,
                  tooltip: 'Update subscriptions',
                  busy: app.updatingSubscriptions,
                  onTap: app.updateSubscriptions,
                ),
                AppMenu(
                  alignRight: true,
                  items: [
                    AppMenuItem(
                      label: 'Add subscription…',
                      icon: AppIcons.link,
                      onTap: () => showAddSubscriptionDialog(context, app),
                    ),
                    AppMenuItem(
                      label: 'Add servers…',
                      icon: AppIcons.edit,
                      onTap: () => showPasteServersDialog(context, app),
                    ),
                    AppMenuItem(
                      label: 'Import from clipboard',
                      icon: AppIcons.copy,
                      onTap: () => importFromClipboard(context, app),
                    ),
                  ],
                  builder: (context, open, toggle) => ToolbarButton(
                    icon: AppIcons.plus,
                    tooltip: 'Add server or subscription',
                    active: open,
                    onTap: toggle,
                  ),
                ),
              ],
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  final filterWidth = (c.maxWidth >= 820 && details != null)
                      ? c.maxWidth - 280 - 16 - 40
                      : c.maxWidth - 40;
                  final compact = filterWidth < 740;
                  final segWidget = SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Segmented<String>(
                      values: _filters,
                      selected: _filter,
                      label: _filterLabel,
                      onChanged: (f) => setState(() => _filter = f),
                    ),
                  );
                  final sortWidget = PopupSelect<ServerSort>(
                    values: ServerSort.values,
                    selected: _sort,
                    label: (sort) => sort.label,
                    onChanged: (sort) => setState(() => _sort = sort),
                  );
                  final subMenu = sub == null
                      ? null
                      : AppMenu(
                          alignRight: true,
                          items: [
                            AppMenuItem(
                              label: 'Edit…',
                              icon: AppIcons.edit,
                              onTap: () =>
                                  showEditSubscriptionDialog(context, app, sub),
                            ),
                            AppMenuItem(
                              label: 'Update now',
                              icon: AppIcons.refresh,
                              onTap: () => app.updateSubscription(sub.id),
                            ),
                            AppMenuItem(
                              label: 'Copy URL',
                              icon: AppIcons.copy,
                              onTap: () {
                                Clipboard.setData(ClipboardData(text: sub.url));
                                showToast(context, 'Subscription URL copied');
                              },
                            ),
                            AppMenuItem(
                              label: 'Remove subscription',
                              icon: AppIcons.trash,
                              destructive: true,
                              onTap: () => removeSubscription(sub),
                            ),
                          ],
                          builder: (context, open, toggle) => ToolbarButton(
                            icon: AppIcons.more,
                            tooltip: 'Subscription actions',
                            active: open,
                            onTap: toggle,
                          ),
                        );
                  final infoWidget = info.isEmpty
                      ? null
                      : Tooltip(
                          message: sub?.lastError ?? info,
                          child: Text(
                            info,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.label,
                            ),
                          ),
                        );

                  final filters = compact
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            segWidget,
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                sortWidget,
                                if (infoWidget != null) ...[
                                  const SizedBox(width: 10),
                                  Expanded(child: infoWidget),
                                ] else
                                  const Spacer(),
                                if (subMenu != null) ...[
                                  const SizedBox(width: 6),
                                  subMenu,
                                ],
                              ],
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Flexible(child: segWidget),
                            const SizedBox(width: 12),
                            sortWidget,
                            const SizedBox(width: 12),
                            if (infoWidget != null) Flexible(child: infoWidget),
                            if (subMenu != null) ...[
                              const SizedBox(width: 6),
                              subMenu,
                            ],
                          ],
                        );

                  if (app.servers.isEmpty) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'No servers yet',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Add a subscription or paste share links / Xray JSON.',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppColors.label,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SmallButton(
                                label: 'Add servers…',
                                onTap: () =>
                                    showPasteServersDialog(context, app),
                              ),
                              const SizedBox(width: 8),
                              SmallButton(
                                label: 'Add subscription…',
                                onTap: () =>
                                    showAddSubscriptionDialog(context, app),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }

                  if (c.maxWidth >= 820) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                filters,
                                const SizedBox(height: 12),
                                Flexible(child: table),
                              ],
                            ),
                          ),
                          if (details != null) ...[
                            const SizedBox(width: 16),
                            SizedBox(
                              width: 280,
                              child: SingleChildScrollView(child: details),
                            ),
                          ],
                        ],
                      ),
                    );
                  }
                  // Narrow: details move under the table; the table scrolls sideways.
                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        filters,
                        const SizedBox(height: 12),
                        table,
                        if (details != null) ...[
                          const SizedBox(height: 16),
                          details,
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
