import 'package:material_ui/material_ui.dart';

import '../../theme/tokens.dart';
import '../widgets/app_icon.dart';
import '../../state/app_controller.dart';
import '../widgets/controls.dart';
import '../widgets/dialogs.dart';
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
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: section == AppSection.home
                ? _SubscriptionCard(key: const ValueKey('sub'), app: app)
                : _StatusCard(key: const ValueKey('status'), app: app),
          ),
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

class _StatusCard extends StatelessWidget {
  const _StatusCard({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final title = switch (app.status) {
      ConnectionStatus.connected => 'Connected',
      ConnectionStatus.connecting => 'Connecting…',
      ConnectionStatus.disconnecting => 'Disconnecting…',
      ConnectionStatus.disconnected => 'Not connected',
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.sidebarBorder),
        borderRadius: BorderRadius.circular(12),
      ),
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
          Text(
            app.isConnected
                ? '${app.selected?.shortName ?? ''} · ${app.sessionLabel}'
                : app.selected?.shortName ?? 'No server selected',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.label,
              fontFeatures: kTabular,
            ),
          ),
        ],
      ),
    );
  }
}

class _SubscriptionCard extends StatelessWidget {
  const _SubscriptionCard({super.key, required this.app});
  final AppController app;

  String _ago(DateTime? t) {
    if (t == null) return 'never';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  String _bytes(int b) {
    if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(1)} GB';
    if (b >= 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(0)} MB';
    return '${(b / 1024).toStringAsFixed(0)} KB';
  }

  @override
  Widget build(BuildContext context) {
    final subs = app.subscriptions;
    final String title;
    final List<String> lines;
    if (subs.isEmpty) {
      title = app.servers.isEmpty ? 'No subscription' : 'Manual servers';
      lines = [app.servers.isEmpty ? 'Add one to get started' : '${app.servers.length} servers'];
    } else if (subs.length == 1) {
      final sub = subs.first;
      final count = app.servers.where((x) => x.subscriptionId == sub.id).length;
      title = sub.name;
      lines = [
        '$count servers · updated ${_ago(sub.updatedAt)}',
        if (sub.total != null && sub.total! > 0)
          '${_bytes((sub.upload ?? 0) + (sub.download ?? 0))} of ${_bytes(sub.total!)} used',
        if (sub.expire != null)
          'Expires ${sub.expire!.year}-${sub.expire!.month.toString().padLeft(2, '0')}-${sub.expire!.day.toString().padLeft(2, '0')}',
      ];
    } else {
      title = '${subs.length} subscriptions';
      lines = ['${app.servers.length} servers'];
    }
    final card = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.sidebarBorder),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          for (final l in lines) ...[
            const SizedBox(height: 4),
            Text(l, style: const TextStyle(fontSize: 12, color: AppColors.label)),
          ],
        ],
      ),
    );
    if (app.servers.isNotEmpty) return card;
    return Hoverable(onTap: () => showAddSubscriptionDialog(context, app), builder: (_, _, _) => card);
  }
}
