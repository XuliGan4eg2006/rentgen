import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/system_proxy.dart';
import '../../l10n/app_strings.dart';
import '../../models/core_activity.dart';
import '../../models/server.dart';
import '../../state/app_controller.dart';
import '../../state/settings.dart';
import '../../theme/tokens.dart';
import '../actions.dart';
import '../map/world_map.dart';
import '../shell/core_activity_dialog.dart';
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/dialogs.dart';
import '../widgets/glass.dart';
import '../widgets/toast.dart';
import '../widgets/toolbar.dart';
import '../widgets/ping.dart';
import 'bottom_row.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.app,
    this.onOpenSettings,
    this.showMobileStatus,
  });
  final AppController app;
  final VoidCallback? onOpenSettings;

  /// Explicit override from [AppShell] so tablet portrait (which already shows
  /// the left [Sidebar]) never duplicates the mobile status card.
  final bool? showMobileStatus;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([app, app.settings]),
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
                  child: LayoutBuilder(
                    builder: (context, c) {
                      final showStatus =
                          showMobileStatus ?? c.maxWidth < 720;
                      final compact = showStatus || c.maxWidth < 720;
                      final short = c.maxHeight < 420;
                      final pad = EdgeInsets.fromLTRB(
                        compact ? 16 : 20,
                        short ? 4 : 8,
                        compact ? 16 : 20,
                        short ? 10 : (compact ? 16 : 20),
                      );
                      final statusBlock = showStatus
                          ? _MobileStatusCard(
                              key: const Key('mobile-status'),
                              app: app,
                              dense: short,
                            )
                          : null;
                      final bottomBlock = sel == null
                          ? _EmptyState(app: app)
                          : BottomRow(app: app);

                      if (short) {
                        return SingleChildScrollView(
                          padding: pad,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: (c.maxHeight - pad.vertical).clamp(
                                0,
                                double.infinity,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (statusBlock != null) ...[
                                  statusBlock,
                                  const SizedBox(height: 8),
                                ],
                                bottomBlock,
                              ],
                            ),
                          ),
                        );
                      }

                      return Padding(
                        padding: pad,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (statusBlock != null) ...[
                              statusBlock,
                              const SizedBox(height: 12),
                            ],
                            const Spacer(),
                            bottomBlock,
                          ],
                        ),
                      );
                    },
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
      child: LayoutBuilder(
        builder: (context, c) {
          final textBlock = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('No servers yet', ru: 'Серверов пока нет', zh: '暂无服务器'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                tr(
                  'Add a subscription URL, or paste vless:// / vmess:// / trojan:// / ss:// links or Xray JSON.',
                  ru: 'Добавьте URL подписки или вставьте ссылки vless:// / vmess:// / trojan:// / ss:// или JSON Xray.',
                  zh: '添加订阅链接，或粘贴 vless:// / vmess:// / trojan:// / ss:// 链接或 Xray JSON 配置。',
                ),
                style: TextStyle(
                  fontSize: 13,
                  color: AppColors.onSurfaceVariant,
                ),
              ),
            ],
          );
          final buttons = Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              _PrimaryButton(
                label: tr(
                  'Paste from clipboard',
                  ru: 'Вставить из буфера',
                  zh: '从剪贴板粘贴',
                ),
                outlined: true,
                onTap: () => importFromClipboard(context, app),
              ),
              _PrimaryButton(
                label: tr(
                  'Add subscription',
                  ru: 'Добавить подписку',
                  zh: '添加订阅',
                ),
                onTap: () => showAddSubscriptionDialog(context, app),
              ),
            ],
          );
          if (c.maxWidth < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [textBlock, const SizedBox(height: 14), buttons],
            );
          }
          return Row(
            children: [
              Expanded(child: textBlock),
              const SizedBox(width: 16),
              buttons,
            ],
          );
        },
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
              : (hover
                    ? Color.lerp(AppColors.primary, Colors.white, 0.16)!
                    : AppColors.primary),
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

  static String _shortBypass(RoutingPreset p) => switch (p) {
    RoutingPreset.bypassLanAndCountry => tr(
      'LAN & Local',
      ru: 'LAN и локальные',
      zh: '局域网和本地',
    ),
    RoutingPreset.bypassLan => tr('LAN', ru: 'LAN', zh: '局域网'),
    RoutingPreset.global => tr('Global', ru: 'Глобальный', zh: '全局'),
    RoutingPreset.rulesOnly => tr('Custom rules', ru: 'Свои правила', zh: '自定义规则'),
  };

  @override
  Widget build(BuildContext context) {
    final watchdogOn = app.settings.watchdogEnabled;
    final watchdogSummary = app.watchdog.snapshot.summary(enabled: watchdogOn);
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    final modeValue = isMobile
        ? (Platform.isIOS ? 'iOS VPN' : 'Android VPN')
        : app.settings.mode.label;

    final actionWidgets = <Widget>[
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
            label: watchdogOn
                ? tr(
                    'Turn watchdog off',
                    ru: 'Отключить watchdog',
                    zh: '关闭看门狗',
                  )
                : tr(
                    'Turn watchdog on',
                    ru: 'Включить watchdog',
                    zh: '开启看门狗',
                  ),
            icon: AppIcons.activity,
            onTap: app.toggleWatchdog,
          ),
          AppMenuItem(
            label: app.watchdog.busy
                ? tr('Checking…', ru: 'Проверка…', zh: '检测中…')
                : tr('Check now', ru: 'Проверить сейчас', zh: '立即检查'),
            icon: AppIcons.refresh,
            onTap: watchdogOn && !app.watchdog.busy
                ? app.checkWatchdogNow
                : null,
          ),
          if (onOpenSettings != null)
            AppMenuItem(
              label: tr(
                'Watchdog settings…',
                ru: 'Настройки watchdog…',
                zh: '看门狗设置…',
              ),
              icon: AppIcons.settings,
              onTap: onOpenSettings,
            ),
        ],
        builder: (context, open, toggle) => ToolbarButton(
          icon: AppIcons.activity,
          tooltip: '${tr('Watchdog', ru: 'Watchdog', zh: '看门狗')} · $watchdogSummary',
          active: watchdogOn || open,
          onTap: toggle,
        ),
      ),
      ToolbarButton(
        icon: app.testingLatency ? AppIcons.stop : AppIcons.bolt,
        tooltip: app.testingLatency
            ? tr('Stop ping checks', ru: 'Остановить проверку пинга', zh: '停止延迟测试')
            : tr('Test latency', ru: 'Проверить задержку', zh: '测试延迟'),
        busy: app.stoppingLatency,
        busyEffect: BusyEffect.pulse,
        onTap: app.testingLatency
            ? app.stopLatency
            : (app.servers.isEmpty ? null : app.testLatency),
      ),
      ToolbarButton(
        icon: AppIcons.refresh,
        tooltip: tr(
          'Update subscriptions',
          ru: 'Обновить подписки',
          zh: '更新订阅',
        ),
        busy: app.updatingSubscriptions,
        onTap: app.updateSubscriptions,
      ),
      if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS))
        ToolbarButton(
          icon: AppIcons.copy,
          tooltip: tr(
            'Copy shell proxy export',
            ru: 'Скопировать экспорт прокси для терминала',
            zh: '复制终端代理导出命令',
          ),
          onTap: () {
            final cmd = SystemProxy.shellExportCommand(
              httpPort: app.settings.httpPort,
              socksPort: app.settings.socksPort,
            );
            Clipboard.setData(ClipboardData(text: cmd));
            showToast(
              context,
              tr(
                'Copied shell proxy export',
                ru: 'Экспорт прокси скопирован',
                zh: '已复制终端代理导出命令',
              ),
            );
          },
        ),
      ToolbarButton(
        icon: AppIcons.plus,
        tooltip: tr(
          'Import from clipboard',
          ru: 'Импорт из буфера обмена',
          zh: '从剪贴板导入',
        ),
        onTap: () => importFromClipboard(context, app),
      ),
    ];

    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth < 780) {
          return PageToolbar(
            title: tr('Home', ru: 'Главная', zh: '主页'),
            bordered: false,
            actions: actionWidgets,
          );
        }
        final showBypass = c.maxWidth >= 900;
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
          child: Row(
            children: [
              Flexible(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _FloatingInfoPill(
                        prefix: tr('Mode:', ru: 'Режим:', zh: '模式：'),
                        value: modeValue,
                        onTap: onOpenSettings,
                      ),
                      if (showBypass) ...[
                        const SizedBox(width: 8),
                        _FloatingInfoPill(
                          prefix: tr('Bypass:', ru: 'Обход:', zh: '绕过：'),
                          value: _shortBypass(app.settings.routingPreset),
                          onTap: onOpenSettings,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _FloatingActionPill(
                label: tr('Inspect Core', ru: 'Диагностика ядра', zh: '查看核心'),
                onTap: () => showCoreActivityDialog(context, app),
              ),
              const SizedBox(width: 8),
              for (var i = 0; i < actionWidgets.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                actionWidgets[i],
              ],
            ],
          ),
        );
      },
    );
  }
}

class _FloatingInfoPill extends StatelessWidget {
  const _FloatingInfoPill({
    required this.prefix,
    required this.value,
    this.onTap,
  });
  final String prefix;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Hoverable(
      onTap: onTap,
      builder: (context, hover, _) => Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: hover
              ? Color.lerp(AppColors.surfaceGlass, Colors.white, 0.05)
              : AppColors.surfaceGlass,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: hover ? AppColors.outlineStrong : AppColors.outline,
          ),
        ),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '$prefix ',
                style: TextStyle(fontSize: 12, color: AppColors.onSurfaceVariant),
              ),
              TextSpan(
                text: value,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FloatingActionPill extends StatelessWidget {
  const _FloatingActionPill({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Hoverable(
      onTap: onTap,
      builder: (context, hover, _) => Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: hover
              ? AppColors.primary.withValues(alpha: 0.14)
              : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: hover
                ? AppColors.primary.withValues(alpha: 0.4)
                : AppColors.outline,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: AppColors.onSurface,
          ),
        ),
      ),
    );
  }
}

/// Compact status + Xray core activity banner shown at the top of Home on
/// mobile screens (where the desktop sidebar is replaced by bottom nav).
class _MobileStatusCard extends StatelessWidget {
  const _MobileStatusCard({
    super.key,
    required this.app,
    this.dense = false,
  });
  final AppController app;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        app.coreActivityNotifier,
        app.clockTickNotifier,
      ]),
      builder: (context, _) {
        final status = app.status;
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
        final ip = app.isConnected ? app.exitIp : null;
        final a = app.coreActivity;
        final coreSummary = !app.isConnected
            ? null
            : a.hasBalancers || a.hasObservatory
            ? [
                if (a.activeOutbound != null)
                  CoreActivity.compactTag(a.activeOutbound!)
                else if (a.probeState == CoreProbeState.probing)
                  'Probing…',
                if (a.activeDelayMs != null) '${a.activeDelayMs} ms',
                if (a.totalNodeCount > 0)
                  '${a.aliveCount}/${a.totalNodeCount} alive',
              ].join(' · ')
            : 'Outbound ${CoreActivity.compactTag(a.activeOutbound ?? 'proxy')}';

        return Glass(
          color: AppColors.surfaceGlass,
          padding: EdgeInsets.symmetric(
            horizontal: dense ? 14 : 16,
            vertical: dense ? 8 : 12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  StatusDot(on: app.isConnected),
                  const SizedBox(width: 8),
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  if (app.isConnected)
                    Text(
                      app.sessionLabel,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.label,
                        fontFeatures: kTabular,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                app.isConnected
                    ? (ip != null
                          ? '${tr('Exit IP', ru: 'Внешний IP', zh: '出口 IP')} $ip'
                          : tr('Tunnel active', ru: 'Туннель активен', zh: '隧道已激活'))
                    : tr(
                        'Tap Connect to route traffic through Xray',
                        ru: 'Нажмите «Подключиться», чтобы направить трафик через Xray',
                        zh: '点击“连接”以通过 Xray 转发流量',
                      ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: AppColors.label),
              ),
              if (coreSummary != null && coreSummary.isNotEmpty) ...[
                const SizedBox(height: 8),
                Hoverable(
                  onTap: () => showCoreActivityDialog(context, app),
                  builder: (context, hover, _) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: hover ? 0.09 : 0.05),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.outline),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Xray · $coreSummary',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppColors.onSurfaceVariant,
                              fontFeatures: kTabular,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        AppIcon(
                          AppIcons.more,
                          size: 14,
                          color: AppColors.sectionLabel,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
