import 'package:material_ui/material_ui.dart';

import '../../l10n/app_strings.dart';
import '../../models/core_activity.dart';
import '../../state/app_controller.dart';
import '../../state/settings.dart';
import '../../theme/tokens.dart';
import '../home/bottom_row.dart';
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/glass.dart';

enum _InspectorTab { nodes, routesDns, events }

/// Opens a live inspector showing Xray-core's balancers, observatory node
/// pings, per-outbound traffic, DNS lookups, switch timeline, and errors.
Future<void> showCoreActivityDialog(BuildContext context, AppController app) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    barrierColor: Colors.black.withValues(alpha: 0.45),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (context, _, _) => Center(child: _CoreActivityDialog(app: app)),
    transitionBuilder: (context, a, _, child) {
      final c = CurvedAnimation(parent: a, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: c,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(c),
          child: child,
        ),
      );
    },
  );
}

class _CoreActivityDialog extends StatefulWidget {
  const _CoreActivityDialog({required this.app});
  final AppController app;

  @override
  State<_CoreActivityDialog> createState() => _CoreActivityDialogState();
}

class _CoreActivityDialogState extends State<_CoreActivityDialog> {
  _InspectorTab _tab = _InspectorTab.nodes;

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 600),
        child: Glass(
          color: AppColors.surfaceCardStrong,
          borderColor: AppColors.outlineStrong,
          padding: const EdgeInsets.all(20),
          child: ListenableBuilder(
            listenable: Listenable.merge([
              app,
              app.coreActivityNotifier,
              app.clockTickNotifier,
            ]),
            builder: (context, _) {
              final activity = app.coreActivity;
              final server = app.selected;
              final now = DateTime.now();
              final errorCount = activity.recentErrors.length;
              final eventCount = errorCount + activity.switchHistory.length;

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tr(
                                'Xray Core Activity',
                                ru: 'Активность Xray Core',
                                zh: 'Xray 核心活动',
                              ),
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                if (server != null) server.shortName,
                                if (app.corePid != null) 'PID ${app.corePid}',
                                if (activity.meta.observatoryKind != null)
                                  activity.meta.observatoryKind!,
                                if (activity.memAllocBytes != null)
                                  'RAM ${CoreActivity.formatBytes(activity.memAllocBytes!)}',
                                if (activity.nextProbeLabel(now) != null)
                                  'next probe ${activity.nextProbeLabel(now)}',
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.label,
                                fontFeatures: kTabular,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Hoverable(
                        onTap: () => Navigator.pop(context),
                        builder: (context, hover, _) => Container(
                          width: 28,
                          height: 28,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(7),
                            color: hover
                                ? Colors.white.withValues(alpha: 0.08)
                                : Colors.transparent,
                          ),
                          child: AppIcon(
                            AppIcons.close,
                            size: 16,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SummaryStrip(activity: activity),
                  const SizedBox(height: 12),
                  _TabBar(
                    selected: _tab,
                    onSelect: (t) => setState(() => _tab = t),
                    nodesCount: activity.totalNodeCount,
                    routesCount:
                        activity.recentRoutes.length +
                        activity.recentDns.length,
                    eventsCount: eventCount,
                    hasErrors: errorCount > 0,
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: switch (_tab) {
                        _InspectorTab.nodes => _NodesTab(
                          activity: activity,
                          app: app,
                        ),
                        _InspectorTab.routesDns => _RoutesDnsTab(
                          app: app,
                          activity: activity,
                          logLevel: app.settings.logLevel,
                        ),
                        _InspectorTab.events => _EventsTab(activity: activity),
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SummaryStrip extends StatelessWidget {
  const _SummaryStrip({required this.activity});
  final CoreActivity activity;

  @override
  Widget build(BuildContext context) {
    Widget metric(String label, String value, {Color? valueColor, String? sub}) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: AppColors2.fieldBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.outline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 10.5,
                  color: AppColors.sectionLabel,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: valueColor ?? AppColors.onSurface,
                  fontFeatures: kTabular,
                ),
              ),
              if (sub != null) ...[
                const SizedBox(height: 1),
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    color: AppColors.label,
                    fontFeatures: kTabular,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        metric(
          tr('Proxy', ru: 'Прокси', zh: '代理'),
          CoreActivity.formatBytes(activity.proxyTotalBytes),
          valueColor: AppColors.primary,
          sub: '${activity.proxyConns} req',
        ),
        const SizedBox(width: 8),
        metric(
          tr('Direct', ru: 'Напрямую', zh: '直连'),
          CoreActivity.formatBytes(activity.directTotalBytes),
          sub: '${activity.directConns} req',
        ),
        const SizedBox(width: 8),
        metric(
          tr('Blocked', ru: 'Заблокировано', zh: '已拦截'),
          '${activity.blockConns}',
          valueColor: activity.blockConns > 0
              ? AppColors2.warning
              : AppColors.onSurfaceVariant,
          sub: activity.rejectedConns > 0
              ? '${activity.rejectedConns} rejected'
              : '0 rejected',
        ),
        const SizedBox(width: 8),
        metric(
          activity.hasBalancers ? 'Switches' : 'Errors',
          activity.hasBalancers
              ? '${activity.switchHistory.length}'
              : '${activity.recentErrors.length}',
          valueColor: !activity.hasBalancers && activity.recentErrors.isNotEmpty
              ? AppColors2.error
              : AppColors.onSurfaceVariant,
          sub: activity.hasBalancers
              ? '${activity.recentErrors.length} warnings'
              : (activity.memAllocBytes != null
                    ? CoreActivity.formatBytes(activity.memAllocBytes!)
                    : '—'),
        ),
      ],
    );
  }
}

class _TabBar extends StatelessWidget {
  const _TabBar({
    required this.selected,
    required this.onSelect,
    required this.nodesCount,
    required this.routesCount,
    required this.eventsCount,
    required this.hasErrors,
  });

  final _InspectorTab selected;
  final ValueChanged<_InspectorTab> onSelect;
  final int nodesCount;
  final int routesCount;
  final int eventsCount;
  final bool hasErrors;

  @override
  Widget build(BuildContext context) {
    Widget tab(_InspectorTab value, String label, {int? count, bool alert = false}) {
      final active = selected == value;
      return Expanded(
        child: Hoverable(
          onTap: () => onSelect(value),
          builder: (context, hover, _) => AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(7),
              color: active
                  ? AppColors2.segmentSelected
                  : hover
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.transparent,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: active
                        ? AppColors2.onSegmentSelected
                        : AppColors.onSurfaceVariant,
                  ),
                ),
                if (count != null && count > 0) ...[
                  const SizedBox(width: 5),
                  Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: alert
                          ? AppColors2.warning
                          : active
                          ? AppColors2.onSegmentSelected.withValues(alpha: 0.8)
                          : AppColors.sectionLabel,
                      fontFeatures: kTabular,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors2.consoleBg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        children: [
          tab(_InspectorTab.nodes, 'Nodes', count: nodesCount),
          tab(_InspectorTab.routesDns, 'Routes & DNS', count: routesCount),
          tab(
            _InspectorTab.events,
            'Events',
            count: eventsCount,
            alert: hasErrors,
          ),
        ],
      ),
    );
  }
}

class _NodesTab extends StatelessWidget {
  const _NodesTab({required this.activity, required this.app});
  final CoreActivity activity;
  final AppController app;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (activity.balancers.isNotEmpty) ...[
          _sectionLabel('BALANCERS'),
          const SizedBox(height: 6),
          for (final b in activity.balancers)
            _BalancerRow(balancer: b, app: app),
          const SizedBox(height: 14),
        ],
        _sectionLabel(
          activity.hasObservatory
              ? 'OUTBOUNDS (${activity.aliveCount}/${activity.totalNodeCount} ALIVE)'
              : 'OUTBOUNDS',
        ),
        const SizedBox(height: 6),
        _OutboundsList(activity: activity, app: app),
      ],
    );
  }
}

class _RoutesDnsTab extends StatefulWidget {
  const _RoutesDnsTab({
    required this.app,
    required this.activity,
    required this.logLevel,
  });
  final AppController app;
  final CoreActivity activity;
  final CoreLogLevel logLevel;

  @override
  State<_RoutesDnsTab> createState() => _RoutesDnsTabState();
}

class _RoutesDnsTabState extends State<_RoutesDnsTab> {
  final _testController = TextEditingController();
  RouteTestResult? _testResult;

  @override
  void dispose() {
    _testController.dispose();
    super.dispose();
  }

  void _runTest() {
    final target = _testController.text.trim();
    if (target.isEmpty) {
      setState(() => _testResult = null);
      return;
    }
    setState(() => _testResult = widget.app.testRoute(target));
  }

  @override
  Widget build(BuildContext context) {
    final activity = widget.activity;
    final dnsEnabled =
        widget.logLevel == CoreLogLevel.debug ||
        widget.logLevel == CoreLogLevel.info;
    final res = _testResult;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel('TEST ROUTE'),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 30,
                child: TextField(
                  controller: _testController,
                  onSubmitted: (_) => _runTest(),
                  style: kMono.copyWith(
                    fontSize: 12,
                    color: AppColors.onSurface,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    hintText: 'Domain or IP (e.g. youtube.com, 192.168.1.1)',
                    hintStyle: TextStyle(
                      fontSize: 12,
                      color: AppColors.sectionLabel,
                    ),
                    filled: true,
                    fillColor: AppColors2.fieldBg,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(7),
                      borderSide: BorderSide(color: AppColors.outline),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(7),
                      borderSide: BorderSide(color: AppColors.outline),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(7),
                      borderSide: BorderSide(color: AppColors.primary),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SmallButton(label: 'Test', onTap: _runTest),
          ],
        ),
        if (res != null) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: AppColors2.fieldBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.outline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        res.resolvedNode != null
                            ? '${res.target} → ${res.outbound} → ${CoreActivity.compactTag(res.resolvedNode!)}'
                            : '${res.target} → ${CoreActivity.compactTag(res.outbound)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: kMono.copyWith(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: res.outbound == 'direct'
                              ? AppColors.onSurfaceVariant
                              : res.outbound == 'block'
                              ? AppColors2.error
                              : AppColors.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _Pill(res.ruleLabel, AppColors.label),
                  ],
                ),
                if (res.note != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    res.note!,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: AppColors.sectionLabel,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        _sectionLabel(
          'RECENT ROUTES (${activity.proxyConns} PROXY · ${activity.directConns} DIRECT${activity.blockConns > 0 ? ' · ${activity.blockConns} BLOCK' : ''})',
        ),
        const SizedBox(height: 6),
        if (activity.recentRoutes.isEmpty)
          _emptyBox('No routed connections recorded yet.')
        else
          _RecentRoutesList(routes: activity.recentRoutes),
        const SizedBox(height: 14),
        _sectionLabel('RECENT DNS (${activity.recentDns.length})'),
        const SizedBox(height: 6),
        if (activity.recentDns.isEmpty)
          _emptyBox(
            dnsEnabled
                ? 'No DNS answers logged yet.'
                : 'Set Core Log Level to Info or Debug in Settings to inspect live DNS queries.',
          )
        else
          _RecentDnsList(events: activity.recentDns),
      ],
    );
  }
}

class _EventsTab extends StatelessWidget {
  const _EventsTab({required this.activity});
  final CoreActivity activity;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (activity.hasBalancers || activity.switchHistory.isNotEmpty) ...[
          _sectionLabel('SWITCH TIMELINE (${activity.switchHistory.length})'),
          const SizedBox(height: 6),
          if (activity.switchHistory.isEmpty)
            _emptyBox('No outbound switches recorded during this session.')
          else
            _SwitchTimelineList(events: activity.switchHistory),
          const SizedBox(height: 14),
        ],
        _sectionLabel('WARNINGS & REJECTIONS (${activity.recentErrors.length})'),
        const SizedBox(height: 6),
        if (activity.recentErrors.isEmpty)
          _emptyBox('No warnings, errors, or rejected connections.')
        else
          _ErrorsList(events: activity.recentErrors),
      ],
    );
  }
}

Widget _sectionLabel(String text) => Text(
  text,
  style: TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.4,
    color: AppColors.sectionLabel,
  ),
);

Widget _emptyBox(String message) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
  decoration: BoxDecoration(
    color: AppColors2.consoleBg,
    borderRadius: BorderRadius.circular(8),
    border: Border.all(color: AppColors.outline),
  ),
  child: Text(
    message,
    style: TextStyle(fontSize: 12, color: AppColors.label),
  ),
);

String _fmtTime(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:'
    '${t.minute.toString().padLeft(2, '0')}:'
    '${t.second.toString().padLeft(2, '0')}';

class _BalancerRow extends StatelessWidget {
  const _BalancerRow({required this.balancer, required this.app});
  final BalancerInfo balancer;
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final override = balancer.overrideTarget;
    final chosen = balancer.chosenTargets;
    final targetLabel = override != null && override.isNotEmpty
        ? '${CoreActivity.compactTag(override)} (pinned)'
        : chosen.isNotEmpty
        ? chosen.map(CoreActivity.compactTag).join(', ')
        : 'auto';

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors2.fieldBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      balancer.tag,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 6),
                    _Pill(balancer.strategy, AppColors.label),
                    if (balancer.fallbackTag != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        'fallback ${CoreActivity.compactTag(balancer.fallbackTag!)}',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.sectionLabel,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  'Chosen: $targetLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: override != null
                        ? AppColors2.warning
                        : AppColors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (override != null && override.isNotEmpty) ...[
            const SizedBox(width: 8),
            SmallButton(
              label: 'Auto',
              onTap: () => app.overrideBalancer(balancer.tag, null),
            ),
          ],
        ],
      ),
    );
  }
}

class _OutboundsList extends StatelessWidget {
  const _OutboundsList({required this.activity, required this.app});
  final CoreActivity activity;
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final tags = <String>{
      ...activity.meta.expectedObservedTags,
      ...activity.meta.proxyTags,
      ...activity.observations.keys,
      for (final tag in activity.outboundTraffic.keys)
        if (!activity.meta.nonProxyTags.contains(tag)) tag,
    }.toList();

    int rank(String tag) {
      if (tag == activity.activeOutbound) return 0;
      final obs = activity.observations[tag];
      if (obs == null) return 2;
      return obs.alive ? 1 : 3;
    }

    tags.sort((a, b) {
      final ra = rank(a), rb = rank(b);
      if (ra != rb) return ra.compareTo(rb);
      final da = activity.observations[a]?.delayMs ?? (1 << 30);
      final db = activity.observations[b]?.delayMs ?? (1 << 30);
      if (da != db) return da.compareTo(db);
      return a.compareTo(b);
    });

    if (tags.isEmpty) {
      return _emptyBox('No proxy outbounds reported yet.');
    }

    return Container(
      decoration: BoxDecoration(
        color: AppColors2.consoleBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        children: [
          for (final (i, tag) in tags.indexed) ...[
            if (i > 0) Container(height: 1, color: AppColors2.rowDivider),
            _OutboundRow(tag: tag, activity: activity, app: app),
          ],
        ],
      ),
    );
  }
}

class _OutboundRow extends StatelessWidget {
  const _OutboundRow({
    required this.tag,
    required this.activity,
    required this.app,
  });

  final String tag;
  final CoreActivity activity;
  final AppController app;

  BalancerInfo? _owningBalancer() {
    for (final b in activity.balancers) {
      if (b.matchesOutbound(tag) || b.fallbackTag == tag) return b;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final obs = activity.observations[tag];
    final traffic = activity.outboundTraffic[tag];
    final endpoint = activity.meta.outboundEndpoints[tag];
    final isActive = tag == activity.activeOutbound;
    final balancer = _owningBalancer();
    final isPinned = balancer?.overrideTarget == tag;

    final dotColor = obs == null
        ? (isActive ? AppColors.primary : AppColors.disabledDot)
        : obs.alive
        ? AppColors.primary
        : AppColors2.error;

    final delayText = obs == null
        ? (activity.hasObservatory ? '…' : '')
        : obs.alive
        ? (obs.delayMs != null ? '${obs.delayMs} ms' : 'ok')
        : 'down';
    final delayColor = obs == null
        ? AppColors.sectionLabel
        : obs.alive
        ? pingColor(obs.delayMs ?? 1)
        : AppColors2.error;

    final trafficLabel = traffic == null
        ? null
        : traffic.totalBps > 0
        ? formatSpeed(traffic.totalBps)
        : traffic.totalBytes > 0
        ? CoreActivity.formatBytes(traffic.totalBytes)
        : null;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: dotColor),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Tooltip(
                        message: tag,
                        child: Text(
                          CoreActivity.compactTag(tag),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: isActive
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: isActive
                                ? AppColors.onPrimaryContainer
                                : AppColors.onSurface,
                          ),
                        ),
                      ),
                    ),
                    if (isPinned) ...[
                      const SizedBox(width: 6),
                      const _Pill('pinned', AppColors2.warning),
                    ] else if (isActive) ...[
                      const SizedBox(width: 6),
                      _Pill(
                        activity.usingFallback ? 'fallback' : 'active',
                        activity.usingFallback
                            ? AppColors2.warning
                            : AppColors.primary,
                      ),
                    ],
                  ],
                ),
                if (endpoint != null ||
                    (obs != null && obs.lastError.isNotEmpty))
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      obs != null && !obs.alive && obs.lastError.isNotEmpty
                          ? obs.lastError
                          : endpoint ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: kMono.copyWith(
                        fontSize: 10.5,
                        color:
                            obs != null &&
                                !obs.alive &&
                                obs.lastError.isNotEmpty
                            ? AppColors2.error
                            : AppColors.sectionLabel,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (trafficLabel != null) ...[
            const SizedBox(width: 8),
            Tooltip(
              message: traffic != null && traffic.totalBytes > 0
                  ? 'Total ${CoreActivity.formatBytes(traffic.totalBytes)}'
                  : '',
              child: Text(
                trafficLabel,
                style: TextStyle(
                  fontSize: 11,
                  color: AppColors.label,
                  fontFeatures: kTabular,
                ),
              ),
            ),
          ],
          if (delayText.isNotEmpty) ...[
            const SizedBox(width: 10),
            SizedBox(
              width: 52,
              child: Text(
                delayText,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 11.5,
                  color: delayColor,
                  fontFeatures: kTabular,
                ),
              ),
            ),
          ],
          if (balancer != null && app.isConnected) ...[
            const SizedBox(width: 8),
            SmallButton(
              label: isPinned ? 'Auto' : 'Pin',
              onTap: () => app.overrideBalancer(
                balancer.tag,
                isPinned ? null : tag,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RecentRoutesList extends StatelessWidget {
  const _RecentRoutesList({required this.routes});
  final List<CoreRouteEvent> routes;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors2.consoleBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        children: [
          for (final (i, r) in routes.take(15).indexed) ...[
            if (i > 0) Container(height: 1, color: AppColors2.rowDivider),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Row(
                children: [
                  Text(
                    _fmtTime(r.time),
                    style: kMono.copyWith(
                      fontSize: 10.5,
                      color: AppColors2.logTime,
                      fontFeatures: kTabular,
                    ),
                  ),
                  const SizedBox(width: 6),
                  _Pill(r.protocol.toUpperCase(), AppColors.sectionLabel),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      r.destination,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: kMono.copyWith(
                        fontSize: 11,
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '→ ${CoreActivity.compactTag(r.outbound)}',
                    style: kMono.copyWith(
                      fontSize: 11,
                      color: r.outbound == 'direct'
                          ? AppColors.label
                          : r.outbound == 'block'
                          ? AppColors2.error
                          : AppColors.primary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RecentDnsList extends StatelessWidget {
  const _RecentDnsList({required this.events});
  final List<CoreDnsEvent> events;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors2.consoleBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        children: [
          for (final (i, e) in events.take(15).indexed) ...[
            if (i > 0) Container(height: 1, color: AppColors2.rowDivider),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Text(
                    _fmtTime(e.time),
                    style: kMono.copyWith(
                      fontSize: 10.5,
                      color: AppColors2.logTime,
                      fontFeatures: kTabular,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e.domain,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: kMono.copyWith(
                            fontSize: 11,
                            color: AppColors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          e.answers.isEmpty
                              ? 'no answer · ${e.server}'
                              : '${e.answers.join(', ')} · ${e.server}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: kMono.copyWith(
                            fontSize: 10,
                            color: e.answers.isEmpty
                                ? AppColors2.warning
                                : AppColors.sectionLabel,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (e.rttMs != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${e.rttMs} ms',
                      style: TextStyle(
                        fontSize: 11,
                        color: pingColor(e.rttMs),
                        fontFeatures: kTabular,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SwitchTimelineList extends StatelessWidget {
  const _SwitchTimelineList({required this.events});
  final List<CoreSwitchEvent> events;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors2.consoleBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        children: [
          for (final (i, e) in events.take(20).indexed) ...[
            if (i > 0) Container(height: 1, color: AppColors2.rowDivider),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Text(
                    _fmtTime(e.time),
                    style: kMono.copyWith(
                      fontSize: 10.5,
                      color: AppColors2.logTime,
                      fontFeatures: kTabular,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      e.from == null
                          ? 'Selected ${CoreActivity.compactTag(e.to)}'
                          : '${CoreActivity.compactTag(e.from!)} → ${CoreActivity.compactTag(e.to)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: kMono.copyWith(
                        fontSize: 11,
                        color: AppColors.onSurface,
                      ),
                    ),
                  ),
                  if (e.delayMs != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${e.delayMs} ms',
                      style: TextStyle(
                        fontSize: 11,
                        color: pingColor(e.delayMs),
                        fontFeatures: kTabular,
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  _Pill(
                    e.reason,
                    e.reason == 'fallback' || e.reason == 'pinned'
                        ? AppColors2.warning
                        : AppColors.primary,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ErrorsList extends StatelessWidget {
  const _ErrorsList({required this.events});
  final List<CoreErrorEvent> events;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors2.consoleBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        children: [
          for (final (i, e) in events.take(20).indexed) ...[
            if (i > 0) Container(height: 1, color: AppColors2.rowDivider),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: e.isError
                            ? AppColors2.error
                            : AppColors2.warning,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _fmtTime(e.time),
                    style: kMono.copyWith(
                      fontSize: 10.5,
                      color: AppColors2.logTime,
                      fontFeatures: kTabular,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    e.module,
                    style: kMono.copyWith(
                      fontSize: 10.5,
                      color: AppColors2.logModule,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      e.message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: kMono.copyWith(
                        fontSize: 11,
                        color: e.isError
                            ? AppColors2.error
                            : AppColors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, this.color);
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
