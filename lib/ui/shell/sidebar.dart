import 'package:material_ui/material_ui.dart';

import '../../core/watchdog.dart';
import '../../theme/tokens.dart';
import '../widgets/app_icon.dart';
import '../../state/app_controller.dart';
import '../widgets/controls.dart';
import '../widgets/glass.dart';
import 'window_chrome.dart';

enum AppSection {
  home('Home', AppIcons.home),
  servers('Servers', AppIcons.servers),
  logs('Logs', AppIcons.logs),
  settings('Settings', AppIcons.settings);

  const AppSection(this.label, this.icon);
  final String label;
  final AppIcons icon;
}

class Sidebar extends StatelessWidget {
  const Sidebar({
    super.key,
    required this.section,
    required this.onSelect,
    required this.app,
  });

  final AppSection section;
  final ValueChanged<AppSection> onSelect;
  final AppController app;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 220,
      decoration: const BoxDecoration(
        color: AppColors.sidebar,
        border: Border(right: BorderSide(color: AppColors.sidebarBorder)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Native traffic lights sit here.
          const WindowDragArea(child: SizedBox(height: 52)),
          const Padding(
            padding: EdgeInsets.fromLTRB(10, 8, 10, 4),
            child: Text(
              'RENTGEN',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: AppColors.sectionLabel,
              ),
            ),
          ),
          for (final s in AppSection.values) ...[
            _NavItem(
              section: s,
              active: s == section,
              onTap: () => onSelect(s),
            ),
            const SizedBox(height: 2),
          ],
          const Expanded(child: WindowDragArea(child: SizedBox.expand())),
          // The connection block and the watchdog stay on every page, so the
          // tunnel is visible from wherever you are.
          _StatusCard(key: const Key('sidebar-status'), app: app),
          const SizedBox(height: 8),
          _WatchdogCard(key: const Key('sidebar-watchdog'), app: app),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.section,
    required this.active,
    required this.onTap,
  });
  final AppSection section;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Hoverable(
      onTap: onTap,
      cursor: SystemMouseCursors.basic,
      builder: (context, hover, _) {
        final color = active
            ? AppColors.onPrimaryContainer
            : AppColors.onSurfaceVariant;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.nav),
            color: active
                ? AppColors.primary.withValues(alpha: 0.14)
                : hover
                ? Colors.white.withValues(alpha: 0.05)
                : Colors.transparent,
          ),
          child: Row(
            children: [
              AppIcon(section.icon, color: color),
              const SizedBox(width: 10),
              Text(
                section.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: color,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The bordered card used at the bottom of the sidebar.
class _SidebarCard extends StatelessWidget {
  const _SidebarCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.sidebarBorder),
        borderRadius: BorderRadius.circular(12),
      ),
      child: child,
    );
  }
}

/// The connection block of the app: state, server, and while connected the
/// session time and exit IP. It lives in the sidebar on every page.
class _StatusCard extends StatelessWidget {
  const _StatusCard({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final status = app.status;
    final server = app.selected;
    final title = switch (status) {
      ConnectionStatus.connected => 'Connected',
      ConnectionStatus.connecting => 'Connecting…',
      ConnectionStatus.disconnecting => 'Disconnecting…',
      ConnectionStatus.disconnected => 'Not connected',
    };
    // Under the server: the session while connected, otherwise what is going on.
    final String? detail = switch (status) {
      ConnectionStatus.connected => app.sessionLabel,
      ConnectionStatus.connecting when app.coreInstallProgress != null =>
        'Downloading Xray-core… ${(app.coreInstallProgress! * 100).round()}%',
      ConnectionStatus.connecting => 'Establishing tunnel…',
      ConnectionStatus.disconnecting => 'Closing the tunnel',
      ConnectionStatus.disconnected when server == null =>
        'Add a subscription to get started',
      ConnectionStatus.disconnected => null,
    };
    final ip = app.isConnected ? app.exitIp : null;

    return _SidebarCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              StatusDot(on: app.isConnected),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _line(server?.shortName ?? 'No server selected'),
          if (detail != null) ...[const SizedBox(height: 4), _line(detail)],
          if (ip != null) ...[const SizedBox(height: 4), _line('IP $ip')],
        ],
      ),
    );
  }

  static Widget _line(String text) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(
      fontSize: 12,
      color: AppColors.label,
      fontFeatures: kTabular,
    ),
  );
}

/// The watchdog card of the sidebar: idle while the watchdog is off or has
/// no connection to watch, otherwise the two probes and the next check.
class _WatchdogCard extends StatelessWidget {
  const _WatchdogCard({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final enabled = app.settings.watchdogEnabled;
    final snap = app.watchdog.snapshot;
    final state = snap.state;
    if (!enabled || (state == WatchdogState.idle && !app.isConnected)) {
      return _SidebarCard(child: _heading('Watchdog · Idle', AppColors.label));
    }

    final dotColor = switch (state) {
      WatchdogState.ok => AppColors.primary,
      WatchdogState.idle || WatchdogState.off => AppColors.disabledDot,
      WatchdogState.degraded ||
      WatchdogState.switching ||
      WatchdogState.noInternet => AppColors2.warning,
      WatchdogState.down || WatchdogState.exhausted => AppColors2.error,
    };
    final naming = state != WatchdogState.ok && state != WatchdogState.idle;
    final headingColor = state == WatchdogState.idle
        ? AppColors.label
        : dotColor;

    Widget probe(String label, bool? ok, int? ms, Color failColor) {
      final (value, color) = switch (ok) {
        true when ms != null => ('$ms ms', AppColors.onSurfaceVariant),
        false => ('down', failColor),
        _ => ('—', AppColors.label),
      };
      return _row(label, value, color);
    }

    return _SidebarCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _heading(
            naming ? 'Watchdog · ${state.label}' : 'Watchdog',
            headingColor,
            dot: dotColor,
          ),
          if (app.settings.watchdogCheckInternet)
            probe(
              'Direct',
              snap.internetOk,
              snap.internetMs,
              AppColors2.warning,
            ),
          probe('Proxy', snap.proxyOk, snap.proxyMs, AppColors2.error),
          if (app.settings.watchdogHotSwap)
            _row(
              'Standby',
              snap.scanning
                  ? 'checking…'
                  : snap.ready > 0
                  ? '${snap.ready} ready'
                  : 'none',
              !snap.scanning && snap.ready > 0
                  ? AppColors.onSurfaceVariant
                  : AppColors.sectionLabel,
            ),
          _row(
            'Next check',
            snap.nextCheckLabel(DateTime.now(), enabled: true),
            AppColors.sectionLabel,
          ),
          if (snap.message.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              snap.message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: AppColors.label),
            ),
          ],
        ],
      ),
    );
  }

  /// The 7 px state dot and a title, in the title colour.
  static Widget _heading(String text, Color color, {Color? dot}) => Row(
    children: [
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: dot ?? AppColors.disabledDot,
        ),
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: color,
          ),
        ),
      ),
    ],
  );

  /// A label on the left and its value on the right.
  static Widget _row(String label, String value, Color color) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontSize: 12, color: AppColors.label),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          value,
          style: TextStyle(fontSize: 12, color: color, fontFeatures: kTabular),
        ),
      ],
    ),
  );
}
