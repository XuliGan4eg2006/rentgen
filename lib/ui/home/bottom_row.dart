import 'package:material_ui/material_ui.dart';

import '../../core/proxy_core.dart';
import '../../models/server.dart';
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
        final speeds = SpeedsCard(sample: app.traffic);
        final picker = ServerPicker(app: app);
        final button = ConnectButton(app: app);

        if (c.maxWidth >= 760) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 260, child: speeds),
                const SizedBox(width: 12),
                Expanded(child: picker),
                const SizedBox(width: 12),
                SizedBox(width: 220, child: button),
              ],
            ),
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

class SpeedsCard extends StatelessWidget {
  const SpeedsCard({super.key, required this.sample});
  final TrafficSample? sample;

  @override
  Widget build(BuildContext context) {
    return Glass(
      color: AppColors.surfaceCard,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: _Speed(
              icon: AppIcons.arrowDown,
              label: 'Download',
              value: sample == null ? '—' : formatSpeed(sample!.downBps),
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
            ),
          ),
        ],
      ),
    );
  }
}

class _Speed extends StatelessWidget {
  const _Speed({required this.icon, required this.label, required this.value});
  final AppIcons icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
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
                style: const TextStyle(fontSize: 12, color: AppColors.label),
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
      ],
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
        color: AppColors.primaryContainer,
        borderRadius: BorderRadius.circular(AppRadii.avatar * size / 40),
      ),
      child: code == null
          ? AppIcon(AppIcons.globe, size: 18 * size / 40, color: AppColors.onPrimaryContainer)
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
  const PingChip({super.key, required this.server, this.testing = false});
  final Server server;
  final bool testing;

  @override
  Widget build(BuildContext context) {
    final color = pingColorFor(server);
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: testing ? 0.45 : 1,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.outlineStrong),
          borderRadius: BorderRadius.circular(AppRadii.chip),
        ),
        child: Text(
          pingLabel(server),
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: color,
            fontFeatures: kTabular,
          ),
        ),
      ),
    );
  }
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

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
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
        ),
        child: Semantics(
          button: true,
          label: 'Choose server',
          child: Hoverable(
            onTap: _menu.toggle,
            builder: (context, hover, press) => Glass(
              color: hover
                  ? const Color(0xF01B2425)
                  : AppColors.surfaceCardStrong,
              borderColor: hover || _menu.isShowing
                  ? AppColors.outlineStrong
                  : AppColors.outline,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  CountryAvatar(code: s.countryCode),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          s.shortName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${s.isBalancer ? 'Balancer · ${s.proxyOutbounds.length} servers' : '${s.protocol} · ${s.security}'} · ${app.sourceName(s)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  PingChip(server: s, testing: app.testingLatency),
                  const SizedBox(width: 14),
                  AnimatedRotation(
                    turns: _menu.isShowing ? 0.5 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: const AppIcon(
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
  }

  double _anchorWidth() =>
      (context.findRenderObject() as RenderBox?)?.size.width ?? 360;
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
                  ? (hover ? const Color(0xFF133540) : AppColors.disconnectBg)
                  : (hover ? const Color(0xFF9ADCEC) : AppColors.primary),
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
