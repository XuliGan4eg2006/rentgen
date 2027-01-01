import 'package:material_ui/material_ui.dart';

import '../../core/proxy_core.dart';
import '../../models/server.dart';
import '../../models/server_sort.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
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

/// Speeds · server picker · connect button. Wraps onto two lines when narrow.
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
          ),
        );
        final picker = ServerPicker(app: app);
        final button = ConnectButton(app: app);

        if (c.maxWidth >= 600) {
          final wide = c.maxWidth >= 760;
          final gap = wide ? 12.0 : 10.0;
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: wide ? 260 : 196, child: speeds),
                SizedBox(width: gap),
                Expanded(child: picker),
                SizedBox(width: gap),
                SizedBox(width: wide ? 220 : 156, child: button),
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

/// Download and upload rates, each above the graph of its last minute.
class SpeedsCard extends StatelessWidget {
  const SpeedsCard({super.key, required this.sample, this.history = const []});
  final TrafficSample? sample;

  /// Recent samples, oldest first (see [AppController.trafficHistory]).
  final List<TrafficSample> history;

  @override
  Widget build(BuildContext context) {
    // Nothing to draw (and no rates) while there is no connection.
    final List<TrafficSample> shown = sample == null ? const [] : history;
    return Glass(
      color: AppColors.surfaceCard,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _Speed(
                icon: AppIcons.arrowDown,
                label: 'Download',
                value: sample == null ? '—' : formatSpeed(sample!.downBps),
                color: AppColors.primary,
                samples: [for (final s in shown) s.downBps],
              ),
            ),
            const SizedBox(width: 16),
            Container(width: 1, color: AppColors.outline),
            const SizedBox(width: 16),
            Expanded(
              child: _Speed(
                icon: AppIcons.arrowUp,
                label: 'Upload',
                value: sample == null ? '—' : formatSpeed(sample!.upBps),
                color: AppColors2.warning,
                samples: [for (final s in shown) s.upBps],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A rate with the graph of its recent samples underneath.
class _Speed extends StatelessWidget {
  const _Speed({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
    required this.samples,
  });
  final AppIcons icon;
  final String label;
  final String value;
  final Color color;
  final List<double> samples;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            AppIcon(icon, size: 14, strokeWidth: 2.4, color: AppColors.label),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: AppColors.label),
              ),
            ),
          ],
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
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w500,
              fontFeatures: kTabular,
            ),
          ),
        ),
        const SizedBox(height: 10),
        TrafficGraph(samples: samples, color: color),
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
      Paint()..color = AppColors.outline,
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
        color: AppColors.primaryContainer,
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
                fontSize: 14 * size / 40,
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
  const ServerPicker({super.key, required this.app});
  final AppController app;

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
                builder: (context, hover, press) => Glass(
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
                  child: Row(
                    children: [
                      CountryAvatar(code: s.countryCode, size: 52),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              s.shortName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 6),
                            _MetaLine(s.stack),
                            const SizedBox(height: 4),
                            _ServerPlace(server: s),
                            const SizedBox(height: 4),
                            _ServerSource(server: s, name: app.sourceName(s)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      PingChip(server: s, status: app.pingStatus(s.id)),
                      const SizedBox(width: 14),
                      AnimatedRotation(
                        turns: _menu.isShowing ? 0.5 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: AppIcon(
                          AppIcons.chevronDown,
                          color: AppColors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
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
        AppIcon(icon!, size: 12, color: AppColors.sectionLabel),
        const SizedBox(width: 6),
      ],
      Expanded(
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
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
      style: TextStyle(fontSize: 12, color: AppColors.onSurfaceVariant),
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
  const ConnectButton({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final status = app.status;
    // "Disconnect" look while connected or tearing down.
    final active =
        status == ConnectionStatus.connected ||
        status == ConnectionStatus.disconnecting;
    final label = switch (status) {
      ConnectionStatus.disconnected => 'Connect',
      ConnectionStatus.connecting => 'Connecting…',
      ConnectionStatus.connected => 'Disconnect',
      ConnectionStatus.disconnecting => 'Disconnecting…',
    };
    final fg = active ? AppColors.onPrimaryContainer : AppColors.onPrimary;

    return Semantics(
      button: true,
      label: label,
      child: Hoverable(
        onTap: app.isBusy ? null : app.toggleConnection,
        builder: (context, hover, press) => AnimatedScale(
          scale: press ? 0.97 : 1,
          duration: const Duration(milliseconds: 120),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
            constraints: const BoxConstraints(minHeight: 64),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadii.card),
              border: Border.all(color: AppColors.primary),
              color: active
                  ? (hover
                        ? Color.lerp(
                            AppColors.disconnectBg,
                            AppColors.primary,
                            0.12,
                          )!
                        : AppColors.disconnectBg)
                  : (hover
                        ? Color.lerp(AppColors.primary, Colors.white, 0.16)!
                        : AppColors.primary),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withValues(
                    alpha: active ? 0.45 : (hover ? 0.42 : 0.3),
                  ),
                  blurRadius: active ? 24 : 18,
                ),
              ],
            ),
            foregroundDecoration: active
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadii.card),
                    // Approximates the inset 0 0 12px glow from the design.
                    gradient: RadialGradient(
                      radius: 1.6,
                      colors: [
                        AppColors.primary.withValues(alpha: 0),
                        AppColors.primary.withValues(alpha: 0.12),
                      ],
                    ),
                  )
                : null,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: app.isBusy
                      ? SizedBox(
                          key: const ValueKey('spin'),
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: fg,
                          ),
                        )
                      : AppIcon(
                          AppIcons.power,
                          key: const ValueKey('icon'),
                          size: 22,
                          strokeWidth: 2.2,
                          color: fg,
                        ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 300),
                    style: TextStyle(
                      fontSize: 16,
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
