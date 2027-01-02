import 'package:material_ui/material_ui.dart';

import '../../core/watchdog.dart';
import '../../l10n/app_strings.dart';
import '../../models/core_activity.dart';
import '../../theme/tokens.dart';
import '../widgets/app_icon.dart';
import '../../state/app_controller.dart';
import '../widgets/controls.dart';
import '../widgets/glass.dart';
import 'core_activity_dialog.dart';
import 'window_chrome.dart';

enum AppSection {
  home(AppIcons.home),
  servers(AppIcons.servers),
  logs(AppIcons.logs),
  settings(AppIcons.settings);

  const AppSection(this.icon);
  final AppIcons icon;

  String get label => switch (this) {
    AppSection.home => tr('Home', ru: 'Главная', zh: '主页'),
    AppSection.servers => tr('Servers', ru: 'Серверы', zh: '服务器'),
    AppSection.logs => tr('Logs', ru: 'Журнал', zh: '日志'),
    AppSection.settings => tr('Settings', ru: 'Настройки', zh: '设置'),
  };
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
      decoration: BoxDecoration(
        color: AppColors.sidebar,
        border: Border(right: BorderSide(color: AppColors.sidebarBorder)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Native traffic lights sit here on macOS.
          if (WindowChrome.isMacOS)
            const WindowDragArea(child: SizedBox(height: 52))
          else
            const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
            child: Row(
              children: [
                const RentgenLogo(size: 22),
                const SizedBox(width: 10),
                Text(
                  'Rentgen',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                    color: AppColors.onSurface,
                  ),
                ),
              ],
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
          Expanded(
            child: Stack(
              children: [
                const Positioned.fill(
                  child: WindowDragArea(child: SizedBox.expand()),
                ),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (app.showUpdateNotice) ...[
                          _UpdateNoticeCard(
                            key: const Key('sidebar-update'),
                            app: app,
                          ),
                          const SizedBox(height: 8),
                        ],
                        // The connection block, watchdog and core activity stay
                        // on every page, so Xray's live state is always visible.
                        _StatusCard(
                          key: const Key('sidebar-status'),
                          app: app,
                        ),
                        const SizedBox(height: 8),
                        _WatchdogCard(
                          key: const Key('sidebar-watchdog'),
                          app: app,
                        ),
                        const SizedBox(height: 8),
                        _CoreActivityCard(
                          key: const Key('sidebar-core'),
                          app: app,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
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
            ? AppColors2.onSegmentSelected
            : AppColors.label;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            color: active
                ? AppColors2.segmentSelected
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
  const _SidebarCard({required this.child, this.borderColor});
  final Widget child;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.surfaceCard,
        border: Border.all(color: borderColor ?? AppColors.outline),
        borderRadius: BorderRadius.circular(12),
      ),
      child: child,
    );
  }
}

/// Compact desktop notification shown in the sidebar when a newer GitHub
/// Release of Rentgen is published. Clicking opens the release page.
class _UpdateNoticeCard extends StatelessWidget {
  const _UpdateNoticeCard({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final release = app.availableUpdate;
    if (release == null) return const SizedBox.shrink();

    return Hoverable(
      onTap: app.openAvailableUpdate,
      builder: (context, hover, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.fromLTRB(11, 9, 8, 9),
        decoration: BoxDecoration(
          color: AppColors.primaryContainer.withValues(
            alpha: hover ? 0.42 : 0.28,
          ),
          border: Border.all(
            color: AppColors.primary.withValues(alpha: hover ? 0.72 : 0.45),
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                StatusDot(on: true),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    tr(
                      'Update available',
                      ru: 'Доступно обновление',
                      zh: '有可用更新',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.onPrimaryContainer,
                    ),
                  ),
                ),
                Tooltip(
                  message: tr(
                    'Dismiss update notification',
                    ru: 'Скрыть уведомление об обновлении',
                    zh: '忽略更新提示',
                  ),
                  child: Hoverable(
                    onTap: app.dismissAvailableUpdate,
                    builder: (context, closeHover, _) => Padding(
                      padding: const EdgeInsets.all(2),
                      child: AppIcon(
                        AppIcons.close,
                        size: 13,
                        color: closeHover
                            ? AppColors.onSurface
                            : AppColors.label,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${release.tag} · ${tr('View release →', ru: 'Открыть релиз →', zh: '查看版本 →')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: kMono.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: AppColors.primary,
                fontFeatures: kTabular,
              ),
            ),
          ],
        ),
      ),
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
    return ValueListenableBuilder<int>(
      valueListenable: app.clockTickNotifier,
      builder: (context, _, _) {
        final status = app.status;
        final server = app.selected;
        final title = switch (status) {
          ConnectionStatus.connected => tr(
            'Connected',
            ru: 'Подключено',
            zh: '已连接',
          ),
          ConnectionStatus.connecting => tr(
            'Connecting…',
            ru: 'Подключение…',
            zh: '正在连接…',
          ),
          ConnectionStatus.disconnecting => tr(
            'Disconnecting…',
            ru: 'Отключение…',
            zh: '正在断开…',
          ),
          ConnectionStatus.disconnected => tr(
            'Not connected',
            ru: 'Не подключено',
            zh: '未连接',
          ),
        };
        final String? detail = switch (status) {
          ConnectionStatus.connected => null,
          ConnectionStatus.connecting when app.coreInstallProgress != null =>
            '${tr('Downloading Xray-core…', ru: 'Загрузка Xray-core…', zh: '正在下载 Xray-core…')} ${(app.coreInstallProgress! * 100).round()}%',
          ConnectionStatus.connecting => tr(
            'Establishing tunnel…',
            ru: 'Установка туннеля…',
            zh: '正在建立隧道…',
          ),
          ConnectionStatus.disconnecting => tr(
            'Closing the tunnel',
            ru: 'Закрытие туннеля',
            zh: '正在关闭隧道',
          ),
          ConnectionStatus.disconnected when server == null => tr(
            'Add a subscription to get started',
            ru: 'Добавьте подписку для начала',
            zh: '添加订阅以开始使用',
          ),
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
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: app.isConnected
                            ? AppColors.primary
                            : AppColors.onSurface,
                      ),
                    ),
                  ),
                  if (app.isConnected) ...[
                    const SizedBox(width: 6),
                    Text(
                      app.sessionLabel,
                      style: kMono.copyWith(
                        fontSize: 11,
                        color: AppColors.label,
                        fontFeatures: kTabular,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              _line(
                server == null
                    ? tr(
                        'No server selected',
                        ru: 'Сервер не выбран',
                        zh: '未选择服务器',
                      )
                    : (app.isAutoSelected
                          ? '${tr('Auto', ru: 'Авто', zh: '自动')} · ${server.shortName}'
                          : server.shortName),
              ),
              if (detail != null) ...[
                const SizedBox(height: 4),
                _line(detail),
              ],
              if (ip != null) ...[
                const SizedBox(height: 4),
                Text(
                  'IP $ip',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: kMono.copyWith(
                    fontSize: 11,
                    color: AppColors.onSurfaceVariant,
                    fontFeatures: kTabular,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  static Widget _line(String text) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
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
      return _SidebarCard(
        child: _heading(
          tr('Watchdog · Idle', ru: 'Watchdog · Ожидание', zh: '看门狗 · 空闲'),
          AppColors.label,
        ),
      );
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
        false => (tr('down', ru: 'недоступен', zh: '离线'), failColor),
        _ => ('—', AppColors.label),
      };
      return _row(label, value, color);
    }

    return _SidebarCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _heading(
            naming
                ? '${tr('Watchdog', ru: 'Watchdog', zh: '看门狗')} · ${state.label}'
                : tr('Watchdog', ru: 'Watchdog', zh: '看门狗'),
            headingColor,
            dot: dotColor,
          ),
          if (app.settings.watchdogCheckInternet)
            probe(
              tr('Direct', ru: 'Напрямую', zh: '直连'),
              snap.internetOk,
              snap.internetMs,
              AppColors2.warning,
            ),
          probe(
            tr('Proxy', ru: 'Прокси', zh: '代理'),
            snap.proxyOk,
            snap.proxyMs,
            AppColors2.error,
          ),
          if (app.settings.watchdogHotSwap)
            _row(
              tr('Standby', ru: 'Резерв', zh: '备用'),
              snap.scanning
                  ? tr('checking…', ru: 'проверка…', zh: '检测中…')
                  : snap.ready > 0
                  ? tr(
                      '${snap.ready} ready',
                      ru: '${snap.ready} готово',
                      zh: '${snap.ready} 个就绪',
                    )
                  : tr('none', ru: 'нет', zh: '无'),
              !snap.scanning && snap.ready > 0
                  ? AppColors.onSurfaceVariant
                  : AppColors.sectionLabel,
            ),
          ValueListenableBuilder<int>(
            valueListenable: app.clockTickNotifier,
            builder: (context, _, _) => _row(
              tr('Next check', ru: 'След. проверка', zh: '下次检查'),
              snap.nextCheckLabel(DateTime.now(), enabled: true),
              AppColors.sectionLabel,
            ),
          ),
          if (snap.message.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              snap.message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: AppColors.label),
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
            style: TextStyle(fontSize: 12, color: AppColors.label),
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

/// Live Xray-core transparency card right under the watchdog: shows what the
/// core is doing right now (observatory probing, chosen balancer server, alive
/// node count, next probe countdown, or active outbound & route count).
class _CoreActivityCard extends StatelessWidget {
  const _CoreActivityCard({super.key, required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        app.coreActivityNotifier,
        app.clockTickNotifier,
      ]),
      builder: (context, _) => _buildCard(context),
    );
  }

  Widget _buildCard(BuildContext context) {
    final status = app.status;
    if (status == ConnectionStatus.disconnected ||
        status == ConnectionStatus.disconnecting) {
      return _SidebarCard(
        child: _WatchdogCard._heading(
          tr('Xray Core · Idle', ru: 'Xray Core · Ожидание', zh: 'Xray 核心 · 空闲'),
          AppColors.label,
        ),
      );
    }
    if (status == ConnectionStatus.connecting) {
      return _SidebarCard(
        child: _WatchdogCard._heading(
          tr(
            'Xray Core · Starting',
            ru: 'Xray Core · Запуск',
            zh: 'Xray 核心 · 启动中',
          ),
          AppColors2.warning,
          dot: AppColors2.warning,
        ),
      );
    }

    final a = app.coreActivity;
    final state = a.probeState;
    final dotColor = switch (state) {
      CoreProbeState.probing || CoreProbeState.degraded => AppColors2.warning,
      CoreProbeState.error => AppColors2.error,
      CoreProbeState.ready || CoreProbeState.none => AppColors.primary,
    };
    final heading = switch (state) {
      CoreProbeState.probing => tr(
        'Xray Core · Probing',
        ru: 'Xray Core · Проверка',
        zh: 'Xray 核心 · 探测中',
      ),
      CoreProbeState.degraded => tr(
        'Xray Core · Fallback',
        ru: 'Xray Core · Резерв',
        zh: 'Xray 核心 · 回退',
      ),
      CoreProbeState.error => tr(
        'Xray Core · All down',
        ru: 'Xray Core · Все недоступны',
        zh: 'Xray 核心 · 全部离线',
      ),
      CoreProbeState.ready || CoreProbeState.none => tr(
        'Xray Core',
        ru: 'Xray Core',
        zh: 'Xray 核心',
      ),
    };
    final isBalancerOrObs = a.hasBalancers || a.hasObservatory;
    final nextProbe = a.nextProbeLabel(DateTime.now());
    final activeTag = a.activeOutbound;
    final activeShort = activeTag == null
        ? null
        : CoreActivity.compactTag(activeTag);
    final delay = a.activeDelayMs;

    Widget row(String label, String value, Color color, {String? tooltip}) {
      final valueWidget = Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.right,
        style: TextStyle(fontSize: 12, color: color, fontFeatures: kTabular),
      );
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 12, color: AppColors.label),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: tooltip != null && tooltip != value
                    ? Tooltip(message: tooltip, child: valueWidget)
                    : valueWidget,
              ),
            ),
          ],
        ),
      );
    }

    return Tooltip(
      message: tr(
        'Click to inspect Xray core outbounds and routes',
        ru: 'Нажмите, чтобы открыть диагностику Xray Core',
        zh: '点击查看 Xray 核心出站和路由详情',
      ),
      waitDuration: const Duration(milliseconds: 700),
      child: Hoverable(
        onTap: () => showCoreActivityDialog(context, app),
        builder: (context, hover, _) => _SidebarCard(
          borderColor: hover ? AppColors.outlineStrong : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _WatchdogCard._heading(
                      heading,
                      dotColor,
                      dot: dotColor,
                    ),
                  ),
                  if (a.recentErrors.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color:
                            (a.recentErrors.any((e) => e.isError)
                                    ? AppColors2.error
                                    : AppColors2.warning)
                                .withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '${a.recentErrors.length}',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: a.recentErrors.any((e) => e.isError)
                              ? AppColors2.error
                              : AppColors2.warning,
                          fontFeatures: kTabular,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  AppIcon(
                    AppIcons.more,
                    size: 14,
                    color: hover
                        ? AppColors.onSurface
                        : AppColors.sectionLabel,
                  ),
                ],
              ),
              if (isBalancerOrObs) ...[
                row(
                  a.hasManualOverride ? 'Pinned' : 'Server',
                  activeShort ??
                      (state == CoreProbeState.probing ? 'probing…' : '—'),
                  a.usingFallback || a.hasManualOverride
                      ? AppColors2.warning
                      : activeShort != null
                      ? AppColors.onSurfaceVariant
                      : AppColors.sectionLabel,
                  tooltip: activeTag,
                ),
                if (delay != null)
                  row('Ping', '$delay ms', pingColor(delay))
                else if (a.fastestDelayMs != null &&
                    state != CoreProbeState.probing)
                  row(
                    'Best ping',
                    '${a.fastestDelayMs} ms',
                    pingColor(a.fastestDelayMs),
                  ),
                if (a.totalNodeCount > 0)
                  row(
                    'Nodes',
                    a.observedCount == 0 && state == CoreProbeState.probing
                        ? 'probing ${a.totalNodeCount}…'
                        : '${a.aliveCount}/${a.totalNodeCount} alive',
                    a.observedCount == 0
                        ? AppColors.sectionLabel
                        : a.aliveCount > 0
                        ? AppColors.onSurfaceVariant
                        : AppColors2.error,
                  ),
                if (nextProbe != null)
                  row('Next probe', nextProbe, AppColors.sectionLabel),
              ] else ...[
                row(
                  'Outbound',
                  activeShort ?? 'proxy',
                  AppColors.onSurfaceVariant,
                  tooltip: activeTag,
                ),
                row(
                  'Routes',
                  (a.proxyConns + a.directConns + a.blockConns) == 0
                      ? 'waiting…'
                      : '${a.proxyConns} proxy'
                            '${a.directConns > 0 ? ' · ${a.directConns} dir' : ''}',
                  (a.proxyConns + a.directConns + a.blockConns) == 0
                      ? AppColors.sectionLabel
                      : AppColors.onSurfaceVariant,
                ),
                if (a.proxyTotalBytes > 0 || a.directTotalBytes > 0)
                  row(
                    'Split',
                    a.directTotalBytes > 0
                        ? '${CoreActivity.formatBytes(a.proxyTotalBytes)} · ${CoreActivity.formatBytes(a.directTotalBytes)} dir'
                        : CoreActivity.formatBytes(a.proxyTotalBytes),
                    AppColors.sectionLabel,
                  ),
              ],
              if (a.statusNote.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  a.statusNote,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AppColors.label),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
