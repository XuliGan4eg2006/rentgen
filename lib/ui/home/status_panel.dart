import 'package:material_ui/material_ui.dart';

import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../widgets/app_icon.dart';
import '../widgets/glass.dart';

class StatusPanel extends StatelessWidget {
  const StatusPanel({super.key, required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final status = app.status;
    final connected = status == ConnectionStatus.connected;
    final title = switch (status) {
      ConnectionStatus.connected => 'Connected',
      ConnectionStatus.connecting => 'Connecting…',
      ConnectionStatus.disconnecting => 'Disconnecting…',
      ConnectionStatus.disconnected => 'Not connected',
    };

    return Glass(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topLeft,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _StatusDot(status: status),
                const SizedBox(width: 12),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 300),
                  style: TextStyle(
                    fontSize: 28,
                    height: 34 / 28,
                    fontWeight: FontWeight.w500,
                    color: connected ? Colors.white : AppColors.onSurface,
                    shadows: [
                      Shadow(
                        color: AppColors.primary.withValues(
                          alpha: connected ? 0.45 : 0,
                        ),
                        blurRadius: 18,
                      ),
                    ],
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    layoutBuilder: (cur, prev) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [...prev, ?cur],
                    ),
                    child: Text(title, key: ValueKey(title)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: connected
                  ? _SessionLine(app: app)
                  : Text(
                      key: ValueKey('$status${app.coreInstallProgress != null}'),
                      switch (status) {
                        ConnectionStatus.connecting when app.coreInstallProgress != null =>
                          'Downloading Xray-core… ${(app.coreInstallProgress! * 100).round()}%',
                        ConnectionStatus.connecting =>
                          'Establishing tunnel to ${app.selected?.shortName ?? ''}',
                        ConnectionStatus.disconnecting => 'Closing the tunnel',
                        _ when app.servers.isEmpty => 'Add a subscription to get started',
                        _ => 'Click Connect to route traffic through Xray',
                      },
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SessionLine extends StatelessWidget {
  const _SessionLine({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final d = app.sessionDuration;
    String two(int v) => v.toString().padLeft(2, '0');
    final time =
        '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
    const style = TextStyle(fontSize: 13, color: AppColors.onSurfaceVariant);

    return DefaultTextStyle(
      style: style,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppIcon(
            AppIcons.clock,
            size: 15,
            color: AppColors.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Text(time, style: style.copyWith(fontFeatures: kTabular)),
          const SizedBox(width: 16),
          Container(width: 1, height: 14, color: AppColors.outlineStrong),
          const SizedBox(width: 16),
          const AppIcon(
            AppIcons.globe,
            size: 15,
            color: AppColors.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          SelectableText('IP ${app.exitIp ?? '—'}', style: style),
        ],
      ),
    );
  }
}

class _StatusDot extends StatefulWidget {
  const _StatusDot({required this.status});
  final ConnectionStatus status;

  @override
  State<_StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<_StatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  bool get _busy =>
      widget.status == ConnectionStatus.connecting ||
      widget.status == ConnectionStatus.disconnecting;

  @override
  void initState() {
    super.initState();
    if (_busy) _pulse.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_StatusDot old) {
    super.didUpdateWidget(old);
    if (_busy) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else {
      _pulse
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.status == ConnectionStatus.connected;
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, _) {
        final p = _pulse.value;
        final color = on
            ? AppColors.primary
            : _busy
            ? Color.lerp(AppColors.disabledDot, AppColors.primary, p)!
            : AppColors.disabledDot;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            boxShadow: [
              BoxShadow(
                color: AppColors.primary.withValues(
                  alpha: on ? 1 : (_busy ? p * 0.8 : 0),
                ),
                blurRadius: 10,
              ),
            ],
          ),
        );
      },
    );
  }
}
