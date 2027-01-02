import 'package:material_ui/material_ui.dart';

import '../../core/proxy_core.dart';
import '../../l10n/app_strings.dart';
import '../../models/core_activity.dart';
import '../../models/server.dart';
import '../../models/server_sort.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../shell/core_activity_dialog.dart';
import '../widgets/app_icon.dart';
import '../widgets/glass.dart';
import '../widgets/ping.dart';
import 'server_menu.dart';

String formatSpeed(double bps) {
  if (bps >= 1e9) return '${(bps / 1e9).toStringAsFixed(1)} GB/s';
  if (bps >= 1e6) return '${(bps / 1e6).toStringAsFixed(1)} MB/s';
  if (bps >= 1e3) return '${(bps / 1e3).toStringAsFixed(0)} KB/s';
  return '${bps.toStringAsFixed(0)} B/s';
}

/// Bottom dashboard on Home:
/// - Desktop (`>= 780px`): 3-card glass row matching the Rentgen web preview —
///   Active Profile (ServerPicker + full-width ConnectButton), Live Throughput
///   (stacked cyan/emerald sparklines), and Balancer Targets / Quick Servers.
/// - Compact / Mobile (`< 780px`): responsive stacked/2-row layout.
class BottomRow extends StatelessWidget {
  const BottomRow({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final speeds = ValueListenableBuilder<TrafficSample?>(
          valueListenable: app.trafficNotifier,
          builder: (context, _, _) => SpeedsCard(
            sample: app.traffic,
            history: app.trafficHistory,
            upColor: AppColors2.success,
          ),
        );

        if (c.maxWidth >= 780) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 12, child: _ActiveProfileCard(app: app)),
                const SizedBox(width: 12),
                Expanded(flex: 10, child: speeds),
                const SizedBox(width: 12),
                Expanded(flex: 11, child: _TargetsCard(app: app)),
              ],
            ),
          );
        }

        final picker = ServerPicker(app: app);
        final button = ConnectButton(app: app);

        if (c.maxWidth >= 600) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 220, child: speeds),
                const SizedBox(width: 10),
                Expanded(child: picker),
                const SizedBox(width: 10),
                SizedBox(width: 164, child: button),
              ],
            ),
          );
        }
        if (c.maxWidth < 520) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              speeds,
              const SizedBox(height: 10),
              picker,
              const SizedBox(height: 10),
              button,
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: speeds),
                  const SizedBox(width: 12),
                  SizedBox(width: 200, child: button),
                ],
              ),
            ),
            const SizedBox(height: 12),
            picker,
          ],
        );
      },
    );
  }
}

/// Shared uppercase card header matching the website's sleek kicker bar.
class _CardKicker extends StatelessWidget {
  const _CardKicker({
    required this.left,
    this.right,
    this.rightColor,
    this.onRightTap,
  });

  final String left;
  final String? right;
  final Color? rightColor;
  final VoidCallback? onRightTap;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 10.5,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.9,
      color: AppColors.sectionLabel,
    );
    Widget? trailing;
    if (right != null) {
      final text = Text(
        right!,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: kMono.copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
          color: rightColor ?? AppColors.sectionLabel,
          fontFeatures: kTabular,
        ),
      );
      trailing = onRightTap == null
          ? text
          : Hoverable(
              onTap: onRightTap,
              builder: (context, hover, _) => Opacity(
                opacity: hover ? 1.0 : 0.88,
                child: text,
              ),
            );
    }

    return Row(
      children: [
        Expanded(
          child: Text(
            left,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          trailing,
        ],
      ],
    );
  }
}

/// Desktop Card 1: Active Profile header + embedded ServerPicker + full-width ConnectButton.
class _ActiveProfileCard extends StatelessWidget {
  const _ActiveProfileCard({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final countLabel = L10n.serverCountUpper(app.servers.length);
    return Glass(
      color: AppColors.surfaceCardStrong,
      borderColor: AppColors.outline,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _CardKicker(
            left: tr('ACTIVE PROFILE', ru: 'АКТИВНЫЙ ПРОФИЛЬ', zh: '当前配置'),
            right: countLabel,
            rightColor: AppColors2.success,
          ),
          const SizedBox(height: 10),
          ServerPicker(app: app, embedded: true),
          const SizedBox(height: 12),
          ConnectButton(app: app, compact: true),
        ],
      ),
    );
  }
}

/// Desktop Card 3: Live Balancer Targets (click to pin via RoutingService) when
/// active config uses balancers/observatory, or Quick Servers switcher otherwise.
class _TargetsCard extends StatelessWidget {
  const _TargetsCard({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CoreActivity>(
      valueListenable: app.coreActivityNotifier,
      builder: (context, activity, _) {
        final hasBalancerNodes =
            activity.running &&
            (activity.hasBalancers || activity.hasObservatory);
        if (hasBalancerNodes) {
          return _buildBalancerCard(context, activity);
        }
        return _buildQuickServersCard(context);
      },
    );
  }

  Widget _buildBalancerCard(BuildContext context, CoreActivity a) {
    final primaryBalancer = a.balancers.isNotEmpty ? a.balancers.first : null;
    final pinnedTarget = primaryBalancer?.overrideTarget;
    final activeTag = a.activeOutbound;

    // Collect candidate tags (observatory entries + balancer targets), sorted
    // alive & fastest first so the top 3 rows are always the most useful.
    final tagSet = <String>{
      ...a.observations.keys,
      for (final b in a.balancers) ...b.chosenTargets,
      if (pinnedTarget != null && pinnedTarget.isNotEmpty) pinnedTarget,
      if (activeTag != null && activeTag.isNotEmpty) activeTag,
    };
    final tags = tagSet.toList()
      ..sort((x, y) {
        if (x == activeTag) return -1;
        if (y == activeTag) return 1;
        final ox = a.observations[x];
        final oy = a.observations[y];
        final ax = ox?.alive ?? false;
        final ay = oy?.alive ?? false;
        if (ax != ay) return ax ? -1 : 1;
        final dx = ox?.delayMs ?? 999999;
        final dy = oy?.delayMs ?? 999999;
        if (dx != dy) return dx.compareTo(dy);
        return x.compareTo(y);
      });
    final shown = tags.take(3).toList();

    return Glass(
      color: AppColors.surfaceCardStrong,
      borderColor: AppColors.outline,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _CardKicker(
            left: tr('BALANCER TARGETS', ru: 'УЗЛЫ БАЛАНСИРОВЩИКА', zh: '负载均衡节点'),
            right: pinnedTarget != null && primaryBalancer != null
                ? tr('RESET AUTO', ru: 'СБРОСИТЬ', zh: '恢复自动')
                : (primaryBalancer != null
                      ? tr('CLICK TO PIN', ru: 'ЗАКРЕПИТЬ', zh: '点击固定')
                      : tr('INSPECT', ru: 'ИНСПЕКТОР', zh: '详情')),
            rightColor: pinnedTarget != null
                ? AppColors.primary
                : AppColors.sectionLabel,
            onRightTap: pinnedTarget != null && primaryBalancer != null
                ? () => app.overrideBalancer(primaryBalancer.tag, null)
                : () => showCoreActivityDialog(context, app),
          ),
          const SizedBox(height: 10),
          if (shown.isEmpty)
            Expanded(
              child: Center(
                child: Text(
                  a.probeState == CoreProbeState.probing
                      ? tr(
                          'Probing balancer nodes…',
                          ru: 'Проверка узлов балансировщика…',
                          zh: '正在探测负载均衡节点…',
                        )
                      : tr(
                          'Waiting for observatory…',
                          ru: 'Ожидание обсерватории…',
                          zh: '等待观测数据…',
                        ),
                  style: TextStyle(fontSize: 12, color: AppColors.label),
                ),
              ),
            )
          else
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < shown.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  _TargetRow(
                    label: CoreActivity.compactTag(shown[i]),
                    trailing: _obsLabel(a.observations[shown[i]]),
                    trailingColor: _obsColor(a.observations[shown[i]]),
                    selected: shown[i] == activeTag || shown[i] == pinnedTarget,
                    onTap: primaryBalancer != null
                        ? () => app.overrideBalancer(
                            primaryBalancer.tag,
                            pinnedTarget == shown[i] ? null : shown[i],
                          )
                        : () => showCoreActivityDialog(context, app),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildQuickServersCard(BuildContext context) {
    final selected = app.selected;
    final auto = app.isAutoSelected;
    final fastest = app.fastestServer;
    final sorted = app.settings.defaultServerSort.apply(app.servers);
    final maxManual = fastest != null ? 2 : 3;
    final shown = sorted.take(maxManual).toList();
    if (!auto &&
        selected != null &&
        !shown.any((s) => s.id == selected.id)) {
      if (shown.length == maxManual && shown.isNotEmpty) {
        shown[shown.length - 1] = selected;
      } else {
        shown.add(selected);
      }
    }

    String pingText(Server s) => s.pingFailed
        ? 'err'
        : s.pingMs != null
        ? '${s.pingMs} ms'
        : '—';

    Color pingColor(Server s) => s.pingFailed
        ? AppColors2.error
        : s.pingMs != null
        ? (s.pingMs! < 120 ? AppColors2.success : AppColors2.warning)
        : AppColors.sectionLabel;

    return Glass(
      color: AppColors.surfaceCardStrong,
      borderColor: AppColors.outline,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _CardKicker(
            left: tr('QUICK SERVERS', ru: 'БЫСТРЫЕ СЕРВЕРЫ', zh: '快捷服务器'),
            right: app.isConnected
                ? tr('INSPECT CORE', ru: 'ЯДРО XRAY', zh: '查看核心')
                : tr('CLICK TO SWITCH', ru: 'ВЫБРАТЬ', zh: '点击切换'),
            rightColor: app.isConnected
                ? AppColors.primary
                : AppColors.sectionLabel,
            onRightTap: app.isConnected
                ? () => showCoreActivityDialog(context, app)
                : null,
          ),
          const SizedBox(height: 10),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (fastest != null)
                _TargetRow(
                  label:
                      '${tr('AUTO', ru: 'АВТО', zh: '自动')} · ${fastest.shortName}',
                  trailing: pingText(fastest),
                  trailingColor: pingColor(fastest),
                  selected: auto,
                  onTap: app.selectAuto,
                ),
              for (var i = 0; i < shown.length; i++) ...[
                if (fastest != null || i > 0) const SizedBox(height: 6),
                _TargetRow(
                  label: shown[i].countryCode != null
                      ? '${shown[i].countryCode} · ${shown[i].shortName}'
                      : shown[i].shortName,
                  trailing: pingText(shown[i]),
                  trailingColor: pingColor(shown[i]),
                  selected: !auto && shown[i].id == selected?.id,
                  onTap: () => app.selectServer(shown[i].id),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  static String _obsLabel(OutboundObservation? obs) {
    if (obs == null) return 'active';
    if (!obs.alive) return 'dead';
    if (obs.delayMs != null) return '${obs.delayMs} ms';
    return 'ok';
  }

  static Color _obsColor(OutboundObservation? obs) {
    if (obs == null) return AppColors.primary;
    if (!obs.alive) return AppColors2.error;
    final ms = obs.delayMs;
    if (ms == null || ms < 120) return AppColors2.success;
    return AppColors2.warning;
  }
}

class _TargetRow extends StatelessWidget {
  const _TargetRow({
    required this.label,
    required this.trailing,
    required this.trailingColor,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String trailing;
  final Color trailingColor;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Hoverable(
      onTap: onTap,
      builder: (context, hover, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: selected
              ? AppColors.primaryContainer.withValues(alpha: 0.34)
              : hover
              ? Colors.white.withValues(alpha: 0.05)
              : AppColors2.consoleBg.withValues(alpha: 0.72),
          border: Border.all(
            color: selected
                ? AppColors.primary.withValues(alpha: 0.55)
                : hover
                ? AppColors.outlineStrong
                : AppColors2.rowDivider,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: kMono.copyWith(
                  fontSize: 11.5,
                  color: selected
                      ? AppColors.onPrimaryContainer
                      : AppColors.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              trailing,
              style: kMono.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: trailingColor,
                fontFeatures: kTabular,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Live throughput card: Downlink and Uplink rates above two full-width
/// stacked sparklines of the last 60 seconds.
class SpeedsCard extends StatelessWidget {
  const SpeedsCard({
    super.key,
    required this.sample,
    this.history = const [],
    this.upColor,
  });

  final TrafficSample? sample;

  /// Recent samples, oldest first (see [AppController.trafficHistory]).
  final List<TrafficSample> history;

  /// Accent colour for the uplink graph (defaults to [AppColors2.warning]).
  final Color? upColor;

  @override
  Widget build(BuildContext context) {
    final List<TrafficSample> shown = sample == null ? const [] : history;
    final downSamples = [for (final s in shown) s.downBps];
    final upSamples = [for (final s in shown) s.upBps];
    final downText = sample == null ? '—' : formatSpeed(sample!.downBps);
    final upText = sample == null ? '—' : formatSpeed(sample!.upBps);

    return Glass(
      color: AppColors.surfaceCardStrong,
      borderColor: AppColors.outline,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _CardKicker(
            left: tr('LIVE THROUGHPUT', ru: 'СКОРОСТЬ ТРАФИКА', zh: '实时流量'),
            right: tr('1S · 60S WINDOW', ru: '1С · 60С ОКНО', zh: '1秒 · 60秒窗口'),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _RateStat(
                  label: tr('Downlink', ru: 'Входящий', zh: '下载'),
                  value: downText,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _RateStat(
                  label: tr('Uplink', ru: 'Исходящий', zh: '上传'),
                  value: upText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TrafficGraph(
            samples: downSamples,
            color: AppColors.primary,
            height: 40,
          ),
          const SizedBox(height: 6),
          TrafficGraph(
            samples: upSamples,
            color: upColor ?? AppColors2.warning,
            height: 26,
          ),
        ],
      ),
    );
  }
}

class _RateStat extends StatelessWidget {
  const _RateStat({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: AppColors.label),
        ),
        const SizedBox(height: 2),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          transitionBuilder: (child, a) =>
              FadeTransition(opacity: a, child: child),
          layoutBuilder: (cur, prev) =>
              Stack(alignment: Alignment.centerLeft, children: [...prev, ?cur]),
          child: Text(
            value,
            key: ValueKey(value),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: kMono.copyWith(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppColors.onSurface,
              fontFeatures: kTabular,
            ),
          ),
        ),
      ],
    );
  }
}

/// A sparkline of one traffic direction: the newest sample at the right
/// edge, zero on the baseline and the busiest sample of the window on top.
class TrafficGraph extends StatelessWidget {
  const TrafficGraph({
    super.key,
    required this.samples,
    required this.color,
    this.height = 34,
    this.maxSamples = AppController.trafficHistoryLength,
  });

  /// Bytes per second, oldest first.
  final List<double> samples;
  final Color color;
  final double height;

  /// The width of the window in samples; fewer samples sit at the right.
  final int maxSamples;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: TrafficGraphPainter(
          samples: samples,
          maxSamples: maxSamples,
          color: color,
        ),
      ),
    );
  }
}

class TrafficGraphPainter extends CustomPainter {
  const TrafficGraphPainter({
    required this.samples,
    required this.maxSamples,
    required this.color,
  });

  /// Bytes per second, oldest first.
  final List<double> samples;

  /// The width of the window in samples; fewer samples sit at the right.
  final int maxSamples;
  final Color color;

  static const stroke = 1.5;

  /// Keeps the stroke inside the widget and above the baseline.
  static double _top(Size size) => stroke / 2;
  static double _bottom(Size size) => size.height - 1;

  /// Where each sample is drawn in [size] (see [TrafficGraph]).
  List<Offset> points(Size size) {
    if (samples.isEmpty) return const [];
    var peak = 0.0;
    for (final value in samples) {
      if (value > peak) peak = value;
    }
    final step = maxSamples > 1 ? size.width / (maxSamples - 1) : size.width;
    final top = _top(size), bottom = _bottom(size);
    return [
      for (final (i, value) in samples.indexed)
        Offset(
          size.width - (samples.length - 1 - i) * step,
          peak <= 0 ? bottom : bottom - (bottom - top) * value / peak,
        ),
    ];
  }

  @override
  void paint(Canvas canvas, Size size) {
    final baseline = _bottom(size);
    canvas.drawLine(
      Offset(0, baseline),
      Offset(size.width, baseline),
      Paint()..color = AppColors.outline.withValues(alpha: 0.7),
    );
    final p = points(size);
    if (p.isEmpty) return;

    // Through the midpoint between each pair, so the line stays smooth.
    final line = Path();
    if (p.length == 1) {
      line
        ..moveTo(p[0].dx - 3, p[0].dy)
        ..lineTo(p[0].dx, p[0].dy);
    } else {
      line.moveTo(p[0].dx, p[0].dy);
      for (var i = 1; i < p.length - 1; i++) {
        final mid = Offset(
          (p[i].dx + p[i + 1].dx) / 2,
          (p[i].dy + p[i + 1].dy) / 2,
        );
        line.quadraticBezierTo(p[i].dx, p[i].dy, mid.dx, mid.dy);
      }
      line.lineTo(p.last.dx, p.last.dy);
    }

    final area = Path.from(line)
      ..lineTo(p.last.dx, baseline)
      ..lineTo(p[0].dx, baseline)
      ..close();
    canvas.drawPath(
      area,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.3), color.withValues(alpha: 0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(TrafficGraphPainter old) =>
      old.samples != samples ||
      old.maxSamples != maxSamples ||
      old.color != color;
}

class AutoAvatar extends StatelessWidget {
  const AutoAvatar({super.key, this.size = 40});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.16),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.52)),
        borderRadius: BorderRadius.circular(AppRadii.avatar * size / 40),
      ),
      child: AppIcon(
        AppIcons.bolt,
        size: 18 * size / 40,
        color: AppColors.primary,
      ),
    );
  }
}

class CountryAvatar extends StatelessWidget {
  const CountryAvatar({super.key, required this.code, this.size = 40});
  final String? code;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors2.avatarSmall,
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.28)),
        borderRadius: BorderRadius.circular(AppRadii.avatar * size / 40),
      ),
      child: code == null
          ? AppIcon(
              AppIcons.globe,
              size: 18 * size / 40,
              color: AppColors.onPrimaryContainer,
            )
          : Text(
              code!,
              style: TextStyle(
                fontSize: 13.5 * size / 40,
                fontWeight: FontWeight.w700,
                color: AppColors.onPrimaryContainer,
              ),
            ),
    );
  }
}

class PingChip extends StatelessWidget {
  const PingChip({
    super.key,
    required this.server,
    this.status = PingStatus.idle,
  });
  final Server server;
  final PingStatus status;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      border: Border.all(color: AppColors.outlineStrong),
      borderRadius: BorderRadius.circular(AppRadii.chip),
    ),
    child: PingIndicator(server: server, status: status, fontSize: 12),
  );
}

class ServerPicker extends StatefulWidget {
  const ServerPicker({super.key, required this.app, this.embedded = false});
  final AppController app;

  /// When true, renders flush inside [_ActiveProfileCard] without a second
  /// outer glass border.
  final bool embedded;

  @override
  State<ServerPicker> createState() => _ServerPickerState();
}

class _ServerPickerState extends State<ServerPicker> {
  final _link = LayerLink();
  final _menu = OverlayPortalController();
  late ServerSort _lastDefault = widget.app.settings.defaultServerSort;
  late ServerSort _sort = _lastDefault;

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return ListenableBuilder(
      listenable: app.settings,
      builder: (context, _) {
        final configured = app.settings.defaultServerSort;
        if (configured != _lastDefault) {
          _lastDefault = configured;
          _sort = configured;
        }
        final Server s = app.selected!;
        final auto = app.isAutoSelected;
        final totalCount = app.servers.length;
        return CompositedTransformTarget(
          link: _link,
          child: OverlayPortal(
            controller: _menu,
            overlayChildBuilder: (context) => ServerMenu(
              link: _link,
              app: app,
              anchorWidth: _anchorWidth(),
              onClose: _menu.hide,
              sort: _sort,
              onSortChanged: (sort) => setState(() => _sort = sort),
            ),
            child: Semantics(
              button: true,
              label: 'Choose server',
              child: Hoverable(
                onTap: _menu.toggle,
                builder: (context, hover, press) {
                  final row = Row(
                    children: [
                      if (auto)
                        AutoAvatar(size: widget.embedded ? 40 : 48)
                      else
                        CountryAvatar(
                          code: s.countryCode,
                          size: widget.embedded ? 40 : 48,
                        ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              auto
                                  ? tr(
                                      'Auto — Fastest',
                                      ru: 'Авто — Самый быстрый',
                                      zh: '自动 — 最快',
                                    )
                                  : s.shortName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: widget.embedded ? 14.5 : 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 3),
                            _MetaLine(
                              auto
                                  ? '${tr('Via', ru: 'Через', zh: '当前')} ${s.shortName} · ${s.stack}'
                                  : s.stack,
                            ),
                            const SizedBox(height: 2),
                            _ServerPlace(server: s),
                            const SizedBox(height: 2),
                            if (auto)
                              _MetaLine(
                                tr(
                                  'Fastest of ${L10n.serverCount(totalCount)}',
                                  ru: 'Самый быстрый из ${L10n.serverCount(totalCount)}',
                                  zh: '自动从 ${L10n.serverCount(totalCount)} 中选择最快节点',
                                ),
                                icon: AppIcons.bolt,
                              )
                            else
                              _ServerSource(
                                server: s,
                                name: app.sourceName(s),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      PingChip(server: s, status: app.pingStatus(s.id)),
                      const SizedBox(width: 8),
                      AnimatedRotation(
                        turns: _menu.isShowing ? 0.5 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: AppIcon(
                          AppIcons.chevronDown,
                          size: 16,
                          color: AppColors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  );
                  if (widget.embedded) {
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        color: hover || _menu.isShowing
                            ? Colors.white.withValues(alpha: 0.04)
                            : Colors.transparent,
                      ),
                      child: row,
                    );
                  }
                  return Glass(
                    color: hover
                        ? Color.lerp(
                            AppColors.surfaceCardStrong,
                            Colors.white,
                            0.04,
                          )!
                        : AppColors.surfaceCardStrong,
                    borderColor: hover || _menu.isShowing
                        ? AppColors.outlineStrong
                        : AppColors.outline,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: row,
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  double _anchorWidth() =>
      (context.findRenderObject() as RenderBox?)?.size.width ?? 360;
}

/// One dim 12 px line under the name of the picker, clipped with an ellipsis.
class _MetaLine extends StatelessWidget {
  const _MetaLine(this.text, {this.icon});
  final String text;
  final AppIcons? icon;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (icon != null) ...[
        AppIcon(icon!, size: 11.5, color: AppColors.sectionLabel),
        const SizedBox(width: 5),
      ],
      Expanded(
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            color: AppColors.onSurfaceVariant,
          ),
        ),
      ),
    ],
  );
}

/// The third line of the picker: the endpoint of the selected config and
/// where it is.
class _ServerPlace extends StatelessWidget {
  const _ServerPlace({required this.server});
  final Server server;

  @override
  Widget build(BuildContext context) {
    final place = server.exitGeo?.city ?? server.country?.name;
    final endpoint = server.address == '—' ? null : server.endpoint;
    if (endpoint == null && place == null) return const SizedBox.shrink();
    return Text.rich(
      TextSpan(
        children: [
          if (endpoint != null)
            TextSpan(text: endpoint, style: kMono.copyWith(fontSize: 11)),
          if (endpoint != null && place != null) const TextSpan(text: ' · '),
          if (place != null) TextSpan(text: place),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11.5, color: AppColors.onSurfaceVariant),
    );
  }
}

/// The last line of the picker: the subscription the config came from, or
/// that it was added by hand.
class _ServerSource extends StatelessWidget {
  const _ServerSource({required this.server, required this.name});
  final Server server;
  final String name;

  @override
  Widget build(BuildContext context) => _MetaLine(
    name,
    icon: server.subscriptionId == null ? AppIcons.edit : AppIcons.link,
  );
}

class ConnectButton extends StatelessWidget {
  const ConnectButton({super.key, required this.app, this.compact = false});
  final AppController app;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final status = app.status;
    // "Disconnect" look while connected or tearing down.
    final active =
        status == ConnectionStatus.connected ||
        status == ConnectionStatus.disconnecting;
    final label = switch (status) {
      ConnectionStatus.disconnected => tr(
        'Connect',
        ru: 'Подключиться',
        zh: '连接',
      ),
      ConnectionStatus.connecting => tr(
        'Connecting…',
        ru: 'Подключение…',
        zh: '正在连接…',
      ),
      ConnectionStatus.connected => tr(
        'Disconnect',
        ru: 'Отключиться',
        zh: '断开连接',
      ),
      ConnectionStatus.disconnecting => tr(
        'Disconnecting…',
        ru: 'Отключение…',
        zh: '正在断开…',
      ),
    };
    final fg = active ? AppColors.primary : AppColors.onPrimary;
    final radius = compact ? 11.0 : AppRadii.card;

    return Semantics(
      button: true,
      label: label,
      child: Hoverable(
        onTap: app.isBusy ? null : app.toggleConnection,
        builder: (context, hover, press) => AnimatedScale(
          scale: press ? 0.98 : 1,
          duration: const Duration(milliseconds: 120),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut,
            constraints: BoxConstraints(minHeight: compact ? 42 : 60),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                color: active
                    ? AppColors.primary.withValues(alpha: 0.45)
                    : AppColors.primary,
              ),
              color: active
                  ? (hover
                        ? AppColors.primary.withValues(alpha: 0.16)
                        : AppColors.disconnectBg)
                  : (hover
                        ? AppColors.onPrimaryContainer
                        : AppColors.primary),
              boxShadow: compact && active
                  ? null
                  : [
                      BoxShadow(
                        color: AppColors.primary.withValues(
                          alpha: active ? 0.35 : (hover ? 0.38 : 0.24),
                        ),
                        blurRadius: active ? 20 : 16,
                      ),
                    ],
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: app.isBusy
                      ? SizedBox(
                          key: const ValueKey('spin'),
                          width: compact ? 16 : 20,
                          height: compact ? 16 : 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: fg,
                          ),
                        )
                      : AppIcon(
                          AppIcons.power,
                          key: const ValueKey('icon'),
                          size: compact ? 16 : 22,
                          strokeWidth: 2.2,
                          color: fg,
                        ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 260),
                    style: TextStyle(
                      fontSize: compact ? 13.5 : 16,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
