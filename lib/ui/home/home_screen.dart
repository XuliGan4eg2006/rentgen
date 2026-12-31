import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/system_proxy.dart';
import '../../models/server.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../actions.dart';
import '../map/world_map.dart';
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/dialogs.dart';
import '../widgets/glass.dart';
import '../widgets/toast.dart';
import '../widgets/toolbar.dart';
import '../widgets/ping.dart';
import 'bottom_row.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.app, this.onOpenSettings});
  final AppController app;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final sel = app.selected;
        final selLat = sel?.lat, selLon = sel?.lon;
        final target = sel == null || selLat == null || selLon == null
            ? null
            : MapTarget(
                id: sel.id,
                position: GeoPoint(selLat, selLon),
                label: sel.placeLabel,
              );
        final seen = <String>{};
        final others = <GeoPoint>[
          for (final s in app.servers)
            if (s.id != sel?.id &&
                s.lat != null &&
                seen.add('${s.lat},${s.lon}'))
              GeoPoint(s.lat!, s.lon!),
        ];

        return Stack(
          children: [
            Positioned.fill(
              child: WorldMap(
                user: app.userLocation,
                target: target,
                others: others,
                connected: app.isConnected,
                connecting: app.status == ConnectionStatus.connecting,
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Toolbar(app: app, onOpenSettings: onOpenSettings),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                    // The connection and the watchdog are shown by the
                    // sidebar, so the page itself only carries the map and
                    // this row.
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: sel == null
                          ? _EmptyState(app: app)
                          : BottomRow(app: app),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    return Glass(
      color: AppColors.surfaceCardStrong,
      padding: const EdgeInsets.all(20),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No servers yet',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 4),
                Text(
                  'Add a subscription URL, or paste vless:// / vmess:// / trojan:// / ss:// links or Xray JSON.',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          _PrimaryButton(
            label: 'Paste from clipboard',
            outlined: true,
            onTap: () => importFromClipboard(context, app),
          ),
          const SizedBox(width: 10),
          _PrimaryButton(
            label: 'Add subscription',
            onTap: () => showAddSubscriptionDialog(context, app),
          ),
        ],
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    required this.label,
    required this.onTap,
    this.outlined = false,
  });
  final String label;
  final VoidCallback onTap;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    return Hoverable(
      onTap: onTap,
      builder: (context, hover, press) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: outlined ? AppColors.outlineStrong : AppColors.primary,
          ),
          color: outlined
              ? Colors.white.withValues(alpha: hover ? 0.08 : 0.04)
              : (hover ? const Color(0xFF9ADCEC) : AppColors.primary),
          boxShadow: outlined
              ? null
              : [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.3),
                    blurRadius: 18,
                  ),
                ],
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: outlined ? AppColors.onSurface : AppColors.onPrimary,
          ),
        ),
      ),
    );
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.app, this.onOpenSettings});
  final AppController app;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final watchdogOn = app.settings.watchdogEnabled;
    final watchdogSummary = app.watchdog.snapshot.summary(enabled: watchdogOn);
    return PageToolbar(
      title: 'Home',
      bordered: false,
      actions: [
        if (app.testingLatency)
          PingProgress(
            completed: app.latencyCompleted,
            total: app.latencyTotal,
          ),
        AppMenu(
          alignRight: true,
          minWidth: 210,
          items: [
            AppMenuItem(
              label: watchdogOn ? 'Turn watchdog off' : 'Turn watchdog on',
              icon: AppIcons.activity,
              onTap: app.toggleWatchdog,
            ),
            AppMenuItem(
              label: app.watchdog.busy ? 'Checking…' : 'Check now',
              icon: AppIcons.refresh,
              onTap: watchdogOn && !app.watchdog.busy
                  ? app.checkWatchdogNow
                  : null,
            ),
            if (onOpenSettings != null)
              AppMenuItem(
                label: 'Watchdog settings…',
                icon: AppIcons.settings,
                onTap: onOpenSettings,
              ),
          ],
          builder: (context, open, toggle) => ToolbarButton(
            icon: AppIcons.activity,
            tooltip: 'Watchdog · $watchdogSummary',
            active: watchdogOn || open,
            onTap: toggle,
          ),
        ),
        ToolbarButton(
          icon: app.testingLatency ? AppIcons.stop : AppIcons.bolt,
          tooltip: app.testingLatency ? 'Stop ping checks' : 'Test latency',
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
        ToolbarButton(
          icon: AppIcons.copy,
          tooltip: 'Copy shell proxy export',
          onTap: () {
            final cmd = SystemProxy.shellExportCommand(
              httpPort: app.settings.httpPort,
              socksPort: app.settings.socksPort,
            );
            Clipboard.setData(ClipboardData(text: cmd));
            showToast(context, 'Copied shell proxy export');
          },
        ),
        ToolbarButton(
          icon: AppIcons.plus,
          tooltip: 'Import from clipboard',
          onTap: () => importFromClipboard(context, app),
        ),
      ],
    );
  }
}
