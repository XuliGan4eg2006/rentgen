import 'package:material_ui/material_ui.dart';

import '../../l10n/app_strings.dart';
import '../../models/server.dart';
import '../../theme/tokens.dart';

/// Ping colour: good < 60 ms, medium otherwise, unreachable in red, untested grey.
Color pingColorFor(Server s) => s.pingMs != null
    ? pingColor(s.pingMs)
    : (s.pingFailed ? AppColors2.error : AppColors.disabledPin);

String pingLabel(Server s) => s.pingMs != null
    ? '${s.pingMs} ms'
    : (s.pingFailed ? tr('Failed', ru: 'Ошибка', zh: '失败') : '—');

/// Replaces stale latency with the state of this profile's current probe.
class PingIndicator extends StatelessWidget {
  const PingIndicator({
    super.key,
    required this.server,
    this.status = PingStatus.idle,
    this.fontSize = 13,
  });
  final Server server;
  final PingStatus status;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final label = switch (status) {
      PingStatus.queued => tr('Queued', ru: 'В очереди', zh: '排队中'),
      PingStatus.testing => tr('Testing…', ru: 'Проверка…', zh: '测试中…'),
      PingStatus.idle => pingLabel(server),
    };
    final color = switch (status) {
      PingStatus.testing => AppColors.primary,
      PingStatus.queued => AppColors.label,
      PingStatus.idle => pingColorFor(server),
    };
    return Semantics(
      label: '${server.name}: $label',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (status == PingStatus.testing) ...[
            SizedBox(
              width: 10,
              height: 10,
              child: CircularProgressIndicator(strokeWidth: 1.5, color: color),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w500,
              color: color,
              fontFeatures: kTabular,
            ),
          ),
        ],
      ),
    );
  }
}

class PingProgress extends StatelessWidget {
  const PingProgress({super.key, required this.completed, required this.total});
  final int completed;
  final int total;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Ping checks: $completed of $total complete',
    child: SizedBox(
      width: 110,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Ping $completed / $total',
            style: TextStyle(fontSize: 11, color: AppColors.label),
          ),
          const SizedBox(height: 5),
          LinearProgressIndicator(
            value: total == 0 ? 0 : completed / total,
            minHeight: 2,
          ),
        ],
      ),
    ),
  );
}
