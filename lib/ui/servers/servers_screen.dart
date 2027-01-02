import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_strings.dart';
import '../../models/server.dart';
import '../../models/server_sort.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../actions.dart';
import '../home/bottom_row.dart';
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/dialogs.dart';
import '../widgets/glass.dart';
import '../widgets/toast.dart';
import '../widgets/toolbar.dart';
import '../widgets/ping.dart';
import 'server_details.dart';
import 'server_table.dart';

String agoLabel(DateTime? t) => L10n.ago(t);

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
      'all' => tr('All', ru: 'Все', zh: '全部'),
      'fav' => tr('Favorites', ru: 'Избранное', zh: '收藏'),
      'manual' => tr('Manual', ru: 'Вручную', zh: '手动'),
      _ => app.subscriptionById(f)?.name ?? '?',
    };
    return '$name · ${app.servers.where((s) => _inFilter(s, f)).length}';
  }

  void copyLink(Server s) {
    final link = s.shareLink;
    if (link == null) {
      showToast(
        context,
        tr(
          'This ${s.protocol} config has no share-link form',
          ru: 'У этого конфига ${s.protocol} нет ссылки для импорта',
          zh: '此 ${s.protocol} 配置没有分享链接格式',
        ),
      );
      return;
    }
    Clipboard.setData(ClipboardData(text: link));
    showToast(
      context,
      tr(
        'Link for ${s.shortName} copied',
        ru: 'Ссылка для ${s.shortName} скопирована',
        zh: '已复制 ${s.shortName} 的链接',
      ),
    );
  }

  Future<void> delete(Server s) async {
    final ok = await confirmDialog(
      context,
      title: tr(
        'Delete ${s.shortName}?',
        ru: 'Удалить ${s.shortName}?',
        zh: '删除 ${s.shortName}？',
      ),
      message: s.subscriptionId == null
          ? tr(
              'This server will be removed permanently.',
              ru: 'Этот сервер будет удалён навсегда.',
              zh: '此服务器将被永久删除。',
            )
          : tr(
              'It will come back the next time ${app.sourceName(s)} is updated.',
              ru: 'Он снова появится при следующем обновлении ${app.sourceName(s)}.',
              zh: '下次更新 ${app.sourceName(s)} 时将重新恢复。',
            ),
      confirmLabel: tr('Delete', ru: 'Удалить', zh: '删除'),
      destructive: true,
    );
    if (ok) await app.deleteServer(s.id);
  }

  Future<void> removeSubscription(Subscription sub) async {
    final count = app.servers.where((s) => s.subscriptionId == sub.id).length;
    final ok = await confirmDialog(
      context,
      title: tr(
        'Remove ${sub.name}?',
        ru: 'Удалить ${sub.name}?',
        zh: '移除 ${sub.name}？',
      ),
      message: tr(
        'Its ${L10n.serverCount(count)} will be removed.',
        ru: 'Будет удалено: ${L10n.serverCount(count)}.',
        zh: '其中的 ${L10n.serverCount(count)} 将被移除。',
      ),
      confirmLabel: tr('Remove', ru: 'Удалить', zh: '移除'),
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
                  ? '${app.subscriptions.first.name} ${tr('updated', ru: 'обновлена', zh: '更新于')} ${agoLabel(app.subscriptions.first.updatedAt)}'
                  : '')
            : '${sub.lastError != null ? '⚠ ' : ''}${tr('updated', ru: 'обновлена', zh: '更新于')} ${agoLabel(sub.updatedAt)}';

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageToolbar(
              title: tr('Servers', ru: 'Серверы', zh: '服务器'),
              search: SearchField(
                hint: tr('Search servers', ru: 'Поиск серверов', zh: '搜索服务器'),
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
                      ? tr(
                          'Stop ping checks',
                          ru: 'Остановить проверку пинга',
                          zh: '停止延迟测试',
                        )
                      : tr(
                          'Test latency of all servers',
                          ru: 'Проверить задержку всех серверов',
                          zh: '测试所有服务器延迟',
                        ),
                  busy: app.stoppingLatency,
                  busyEffect: BusyEffect.pulse,
                  onTap: app.testingLatency
                      ? app.stopLatency
                      : (app.servers.isEmpty ? null : app.testLatency),
                ),
                ToolbarButton(
                  icon: AppIcons.refresh,
                  tooltip: tr(
                    'Update subscriptions',
                    ru: 'Обновить подписки',
                    zh: '更新订阅',
                  ),
                  busy: app.updatingSubscriptions,
                  onTap: app.updateSubscriptions,
                ),
                AppMenu(
                  alignRight: true,
                  items: [
                    AppMenuItem(
                      label: tr(
                        'Add subscription…',
                        ru: 'Добавить подписку…',
                        zh: '添加订阅…',
                      ),
                      icon: AppIcons.link,
                      onTap: () => showAddSubscriptionDialog(context, app),
                    ),
                    AppMenuItem(
                      label: tr(
                        'Add servers…',
                        ru: 'Добавить серверы…',
                        zh: '添加服务器…',
                      ),
                      icon: AppIcons.edit,
                      onTap: () => showPasteServersDialog(context, app),
                    ),
                    AppMenuItem(
                      label: tr(
                        'Import from clipboard',
                        ru: 'Импорт из буфера обмена',
                        zh: '从剪贴板导入',
                      ),
                      icon: AppIcons.copy,
                      onTap: () => importFromClipboard(context, app),
                    ),
                  ],
                  builder: (context, open, toggle) => ToolbarButton(
                    icon: AppIcons.plus,
                    tooltip: tr(
                      'Add server or subscription',
                      ru: 'Добавить сервер или подписку',
                      zh: '添加服务器或订阅',
                    ),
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
                              label: tr('Edit…', ru: 'Изменить…', zh: '编辑…'),
                              icon: AppIcons.edit,
                              onTap: () =>
                                  showEditSubscriptionDialog(context, app, sub),
                            ),
                            AppMenuItem(
                              label: tr(
                                'Update now',
                                ru: 'Обновить сейчас',
                                zh: '立即更新',
                              ),
                              icon: AppIcons.refresh,
                              onTap: () => app.updateSubscription(sub.id),
                            ),
                            AppMenuItem(
                              label: tr(
                                'Copy URL',
                                ru: 'Копировать URL',
                                zh: '复制链接',
                              ),
                              icon: AppIcons.copy,
                              onTap: () {
                                Clipboard.setData(ClipboardData(text: sub.url));
                                showToast(
                                  context,
                                  tr(
                                    'Subscription URL copied',
                                    ru: 'URL подписки скопирован',
                                    zh: '订阅链接已复制',
                                  ),
                                );
                              },
                            ),
                            AppMenuItem(
                              label: tr(
                                'Remove subscription',
                                ru: 'Удалить подписку',
                                zh: '移除订阅',
                              ),
                              icon: AppIcons.trash,
                              destructive: true,
                              onTap: () => removeSubscription(sub),
                            ),
                          ],
                          builder: (context, open, toggle) => ToolbarButton(
                            icon: AppIcons.more,
                            tooltip: tr(
                              'Subscription actions',
                              ru: 'Действия с подпиской',
                              zh: '订阅操作',
                            ),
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
                            style: TextStyle(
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
                          Text(
                            tr(
                              'No servers yet',
                              ru: 'Серверов пока нет',
                              zh: '暂无服务器',
                            ),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            tr(
                              'Add a subscription or paste share links / Xray JSON.',
                              ru: 'Добавьте подписку или вставьте ссылки / JSON Xray.',
                              zh: '添加订阅或粘贴分享链接 / Xray JSON。',
                            ),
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
                                label: tr(
                                  'Add servers…',
                                  ru: 'Добавить серверы…',
                                  zh: '添加服务器…',
                                ),
                                onTap: () =>
                                    showPasteServersDialog(context, app),
                              ),
                              const SizedBox(width: 8),
                              SmallButton(
                                label: tr(
                                  'Add subscription…',
                                  ru: 'Добавить подписку…',
                                  zh: '添加订阅…',
                                ),
                                onTap: () =>
                                    showAddSubscriptionDialog(context, app),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }

                  final autoBanner = _AutoProfileBanner(app: app);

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
                                const SizedBox(height: 10),
                                autoBanner,
                                const SizedBox(height: 10),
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
                        const SizedBox(height: 10),
                        autoBanner,
                        const SizedBox(height: 10),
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

class _AutoProfileBanner extends StatelessWidget {
  const _AutoProfileBanner({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final target = app.isAutoSelected ? app.selected : app.fastestServer;
    if (target == null) return const SizedBox.shrink();
    final selected = app.isAutoSelected;
    final connected = selected && app.isConnected;

    return Hoverable(
      key: const Key('servers-auto-profile'),
      onTap: app.selectAuto,
      builder: (context, hover, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.primary.withValues(alpha: 0.12)
              : hover
              ? Colors.white.withValues(alpha: 0.04)
              : AppColors2.tableBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? AppColors.primary.withValues(alpha: 0.48)
                : AppColors.sidebarBorder,
          ),
        ),
        child: Row(
          children: [
            if (connected) ...[
              const StatusDot(on: true),
              const SizedBox(width: 8),
            ],
            const AutoAvatar(size: 30),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    tr(
                      'Auto — Fastest',
                      ru: 'Авто — Самый быстрый',
                      zh: '自动 — 最快',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: selected
                          ? AppColors.onPrimaryContainer
                          : AppColors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '${tr('Via', ru: 'Через', zh: '当前')} ${target.shortName} · ${target.stack}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: AppColors.label),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            PingIndicator(
              server: target,
              status: app.pingStatus(target.id),
              fontSize: 12,
            ),
            const SizedBox(width: 10),
            SmallButton(
              label: connected
                  ? tr('Disconnect', ru: 'Отключить', zh: '断开')
                  : (selected
                        ? tr('Connect', ru: 'Подключить', zh: '连接')
                        : tr('Use Auto', ru: 'Выбрать Авто', zh: '使用自动')),
              onTap: app.isBusy
                  ? null
                  : connected
                  ? app.disconnect
                  : (selected ? app.connectToAuto : app.selectAuto),
            ),
          ],
        ),
      ),
    );
  }
}
