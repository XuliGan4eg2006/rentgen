import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_updater.dart';
import '../../core/latency.dart';
import '../../core/system_proxy.dart';
import '../../l10n/app_strings.dart';
import '../../models/server_sort.dart';
import '../../state/app_controller.dart';
import '../../state/settings.dart';
import '../../theme/tokens.dart';
import '../widgets/controls.dart';
import '../widgets/routing_rules_dialog.dart';
import '../widgets/split_tunnel_dialog.dart';
import '../widgets/toast.dart';
import '../widgets/toolbar.dart';

class _Row {
  const _Row(this.title, this.control, {this.description});
  final String title;
  final String? description;
  final Widget control;

  bool matches(String q) =>
      q.isEmpty ||
      title.toLowerCase().contains(q) ||
      (description?.toLowerCase().contains(q) ?? false);
}

class _Section {
  const _Section(this.title, this.rows, {this.pinnedColumn});
  final String title;
  final List<_Row> rows;
  final int? pinnedColumn;
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.app});
  final AppController app;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _query = '';
  bool _checkingCore = false;

  SettingsStore get s => widget.app.settings;

  String _ago(DateTime? t) => L10n.updatedAgo(t);

  bool _validPort(String v, int other) {
    final n = int.tryParse(v);
    return n != null && n >= 1 && n <= 65535 && n != other;
  }

  AppController get app => widget.app;

  Future<void> _checkCore() async {
    if (app.coreVersion == null) {
      await app.installCore();
      return;
    }
    setState(() => _checkingCore = true);
    final msg = await app.checkCoreUpdate();
    if (!mounted) return;
    setState(() => _checkingCore = false);
    showToast(context, msg);
  }

  Future<void> _checkAppUpdate() async {
    if (app.availableUpdate != null) {
      await app.openAvailableUpdate();
      return;
    }
    final msg = await app.checkAppUpdate();
    if (!mounted) return;
    showToast(context, msg);
  }

  void _setMode(ConnectionMode m) {
    s.update((s) => s.mode = m);
    if (m == ConnectionMode.tun) {
      if (!kIsWeb && Platform.isLinux) {
        if (!app.linuxTunCapsGranted) {
          showToast(
            context,
            tr(
              'TUN mode needs CAP_NET_ADMIN — click Grant caps or connect to enter your password',
              ru: 'Режиму TUN требуется CAP_NET_ADMIN — нажмите «Выдать права» или подключитесь для ввода пароля',
              zh: 'TUN 模式需要 CAP_NET_ADMIN — 点击“授予权限”或在连接时输入密码',
            ),
          );
        }
      } else if (!kIsWeb && Platform.isWindows) {
        showToast(
          context,
          tr(
            'Windows TUN uses Wintun — run Rentgen as Administrator to create the TUN adapter',
            ru: 'Windows TUN использует Wintun — запустите Rentgen от имени администратора для создания адаптера',
            zh: 'Windows TUN 使用 Wintun — 请以管理员身份运行 Rentgen 以创建 TUN 适配器',
          ),
        );
      } else {
        showToast(
          context,
          tr(
            'Native TUN uses macOS VPN extension (requires signed build — see docs/native-vpn.md)',
            ru: 'Нативный TUN использует VPN-расширение macOS (требуется подписанная сборка — см. docs/native-vpn.md)',
            zh: '原生 TUN 使用 macOS VPN 扩展（需要签名版本 — 请参阅 docs/native-vpn.md）',
          ),
        );
      }
    }
  }

  bool _inRange(String value, int min, int max) {
    final number = int.tryParse(value);
    return number != null && number >= min && number <= max;
  }

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;
  bool get _isIOS => !kIsWeb && Platform.isIOS;
  bool get _isMobile => _isAndroid || _isIOS;

  List<_Section> _sections() => [
    _Section(tr('CONNECTION', ru: 'ПОДКЛЮЧЕНИЕ', zh: '连接'), [
      if (_isMobile)
        _Row(
          tr('Mode', ru: 'Режим', zh: '模式'),
          Text(
            _isIOS ? 'iOS VPN' : 'Android VPN',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: AppColors.primary,
            ),
          ),
          description: _isIOS
              ? tr(
                  'Routes all device apps through iOS NetworkExtension + libXray',
                  ru: 'Направляет трафик всех приложений через iOS NetworkExtension + libXray',
                  zh: '通过 iOS NetworkExtension + libXray 代理所有设备应用',
                )
              : tr(
                  'Routes all device apps through Android VpnService + libXray',
                  ru: 'Направляет трафик всех приложений через Android VpnService + libXray',
                  zh: '通过 Android VpnService + libXray 代理所有设备应用',
                ),
        )
      else
        _Row(
          tr('Mode', ru: 'Режим', zh: '模式'),
          description: tr(
            'TUN routes all apps; proxy only apps that respect system settings',
            ru: 'TUN перенаправляет все приложения; прокси — только поддерживающие системный прокси',
            zh: 'TUN 代理所有应用；系统代理仅代理遵循系统设置的应用',
          ),
          Segmented<ConnectionMode>(
            values: ConnectionMode.values,
            selected: s.mode,
            label: (m) => m.label,
            onChanged: _setMode,
          ),
        ),
      if (!kIsWeb && Platform.isLinux)
        _Row(
          tr('TUN permissions', ru: 'Права TUN', zh: 'TUN 权限'),
          description: app.linuxTunCapsGranted
              ? tr(
                  'CAP_NET_ADMIN & routing ready — TUN mode works without root',
                  ru: 'CAP_NET_ADMIN и маршрутизация настроены — TUN работает без root',
                  zh: 'CAP_NET_ADMIN 与路由已就绪 — TUN 模式无需 root 运行',
                )
              : tr(
                  'Grant CAP_NET_ADMIN & configure rp_filter for TUN mode (asks for password)',
                  ru: 'Выдать CAP_NET_ADMIN и настроить rp_filter для TUN (потребуется пароль)',
                  zh: '授予 CAP_NET_ADMIN 并配置 rp_filter 以启用 TUN 模式（需要输入密码）',
                ),
          SmallButton(
            label: app.grantingLinuxTunCaps
                ? tr('Authorizing…', ru: 'Авторизация…', zh: '授权中…')
                : (app.linuxTunCapsGranted
                      ? tr('Granted ✓', ru: 'Выдано ✓', zh: '已授予 ✓')
                      : tr('Grant caps', ru: 'Выдать права', zh: '授予权限')),
            busy: app.grantingLinuxTunCaps,
            onTap: app.grantingLinuxTunCaps ? null : app.grantLinuxTunCaps,
          ),
        ),
      _Row(
        tr('Connect on launch', ru: 'Подключаться при запуске', zh: '启动时自动连接'),
        AppSwitch(
          label: tr('Connect on launch', ru: 'Подключаться при запуске', zh: '启动时自动连接'),
          value: s.connectOnLaunch,
          onChanged: (v) => s.update((s) => s.connectOnLaunch = v),
        ),
      ),
      _Row(
        tr('Reconnect automatically', ru: 'Переподключаться автоматически', zh: '自动重连'),
        description: tr(
          'After sleep or network change',
          ru: 'После сна или смены сети',
          zh: '休眠唤醒或切换网络后',
        ),
        AppSwitch(
          label: tr('Reconnect automatically', ru: 'Переподключаться автоматически', zh: '自动重连'),
          value: s.reconnectAutomatically,
          onChanged: (v) => s.update((s) => s.reconnectAutomatically = v),
        ),
      ),
    ]),
    _Section(tr('PING', ru: 'ПИНГ', zh: '延迟测试'), [
      _Row(
        tr('Parallel pingers', ru: 'Параллельные проверки', zh: '并发测试数'),
        description: tr(
          '1–32 configs at once. Changes apply to the next run.',
          ru: 'От 1 до 32 конфигов одновременно. Применится при следующем запуске.',
          zh: '同时测试 1–32 个配置，下次测试生效。',
        ),
        AppTextField(
          value: '${s.pingConcurrency}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 32),
          onCommit: (v) => s.update((s) => s.pingConcurrency = int.parse(v)),
        ),
      ),
      _Row(
        tr('Timeout (seconds)', ru: 'Таймаут (секунды)', zh: '超时时间（秒）'),
        description: tr(
          '1–60 seconds per request or core startup.',
          ru: '1–60 секунд на запрос или запуск ядра.',
          zh: '每次请求或核心启动 1–60 秒。',
        ),
        AppTextField(
          value: '${s.pingTimeoutSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 60),
          onCommit: (v) => s.update((s) => s.pingTimeoutSeconds = int.parse(v)),
        ),
      ),
      _Row(
        tr('Attempts per config', ru: 'Попыток на конфиг', zh: '每配置测试次数'),
        description: tr(
          '1–10 requests. Keeps the fastest successful result.',
          ru: '1–10 запросов. Сохраняется лучший успешный результат.',
          zh: '1–10 次请求，保留最快的成功结果。',
        ),
        AppTextField(
          value: '${s.pingAttempts}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 10),
          onCommit: (v) => s.update((s) => s.pingAttempts = int.parse(v)),
        ),
      ),
    ]),
    _Section(tr('WATCHDOG', ru: 'WATCHDOG', zh: '看门狗'), [
      _Row(
        tr('Watch the connection', ru: 'Следить за соединением', zh: '监控连接状态'),
        description: s.watchdogEnabled
            ? app.watchdog.snapshot.summary(enabled: true)
            : tr(
                'Periodically probe the tunnel and swap out a dead config',
                ru: 'Периодически проверять туннель и переключаться при сбое',
                zh: '定期检测隧道并在节点失效时自动切换',
              ),
        AppSwitch(
          label: tr('Watch the connection', ru: 'Следить за соединением', zh: '监控连接状态'),
          value: s.watchdogEnabled,
          onChanged: (v) => s.update((s) => s.watchdogEnabled = v),
        ),
      ),
      _Row(
        tr('Health check', ru: 'Проверка связи', zh: '健康检查'),
        description: s.watchdogEnabled
            ? '${tr('Next check:', ru: 'След. проверка:', zh: '下次检查：')} ${app.watchdog.snapshot.nextCheckLabel(DateTime.now(), enabled: true)}'
            : tr(
                'Enable the watchdog to run periodic health checks',
                ru: 'Включите watchdog для регулярных проверок',
                zh: '启用看门狗以运行定期健康检查',
              ),
        SmallButton(
          label: app.watchdog.busy
              ? tr('Checking…', ru: 'Проверка…', zh: '检查中…')
              : tr('Check now', ru: 'Проверить', zh: '立即检查'),
          busy: app.watchdog.busy,
          onTap: s.watchdogEnabled ? app.checkWatchdogNow : null,
        ),
      ),
      _Row(
        tr('Check interval (seconds)', ru: 'Интервал проверки (сек)', zh: '检查间隔（秒）'),
        description: tr(
          '5–3600 seconds between checks.',
          ru: '5–3600 секунд между проверками.',
          zh: '每次检查间隔 5–3600 秒。',
        ),
        AppTextField(
          value: '${s.watchdogIntervalSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 5, 3600),
          onCommit: (v) =>
              s.update((s) => s.watchdogIntervalSeconds = int.parse(v)),
        ),
      ),
      _Row(
        tr('Proxy check URL', ru: 'URL проверки прокси', zh: '代理检测 URL'),
        description: tr(
          'URL fetched through the running proxy',
          ru: 'Адрес, запрашиваемый через активный прокси',
          zh: '通过当前代理访问的测试地址',
        ),
        AppTextField(
          value: s.watchdogProxyUrl,
          validator: isValidProbeUrl,
          onCommit: (v) => s.update((s) => s.watchdogProxyUrl = v),
        ),
      ),
      _Row(
        tr('Check direct connection too', ru: 'Проверять и прямое соединение', zh: '同时检测直连网络'),
        description: tr(
          'Also probe without the proxy to detect local outages',
          ru: 'Также проверять без прокси, чтобы выявить пропажу интернета',
          zh: '不使用代理进行检测以判断本地网络是否中断',
        ),
        AppSwitch(
          label: tr('Check direct connection too', ru: 'Проверять и прямое соединение', zh: '同时检测直连网络'),
          value: s.watchdogCheckInternet,
          onChanged: (v) => s.update((s) => s.watchdogCheckInternet = v),
        ),
      ),
      _Row(
        tr('Direct check URL', ru: 'URL прямой проверки', zh: '直连检测 URL'),
        description: tr(
          'URL fetched directly without the proxy',
          ru: 'Адрес, запрашиваемый напрямую без прокси',
          zh: '不经过代理直接访问的测试地址',
        ),
        AppTextField(
          value: s.watchdogInternetUrl,
          validator: isValidProbeUrl,
          onCommit: (v) => s.update((s) => s.watchdogInternetUrl = v),
        ),
      ),
      _Row(
        tr('Check timeout (seconds)', ru: 'Таймаут проверки (сек)', zh: '检测超时（秒）'),
        description: tr(
          '1–60 seconds per probe request.',
          ru: '1–60 секунд на один проверочный запрос.',
          zh: '单次探测请求 1–60 秒。',
        ),
        AppTextField(
          value: '${s.watchdogTimeoutSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 60),
          onCommit: (v) =>
              s.update((s) => s.watchdogTimeoutSeconds = int.parse(v)),
        ),
      ),
      _Row(
        tr('Failures before acting', ru: 'Ошибок до срабатывания', zh: '触发切换前失败次数'),
        description: tr(
          '1–20 consecutive failed checks before declaring dead.',
          ru: '1–20 неудачных проверок подряд до признания сервера нерабочим.',
          zh: '连续失败 1–20 次后判定节点失效。',
        ),
        AppTextField(
          value: '${s.watchdogFailures}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 1, 20),
          onCommit: (v) => s.update((s) => s.watchdogFailures = int.parse(v)),
        ),
      ),
      _Row(
        tr('Switch to a working config', ru: 'Переключаться на рабочий конфиг', zh: '自动切换到可用节点'),
        description: tr(
          'Probe other servers and reconnect to the first working one',
          ru: 'Проверить другие серверы и переключиться на первый рабочий',
          zh: '探测其他服务器并重连至第一个可用节点',
        ),
        AppSwitch(
          label: tr('Switch to a working config', ru: 'Переключаться на рабочий конфиг', zh: '自动切换到可用节点'),
          value: s.watchdogAutoSwitch,
          onChanged: (v) => s.update((s) => s.watchdogAutoSwitch = v),
        ),
      ),
      _Row(
        tr('Pre-check other configs', ru: 'Предпроверка резервных конфигов', zh: '后台预检备用节点'),
        description: tr(
          'Test other servers in the background, so a dead one is swapped for a server known to work without waiting for a probe',
          ru: 'Проверять другие серверы в фоне, чтобы при сбое сразу переключиться на заведомо рабочий',
          zh: '在后台测试其他节点，失效时无需等待即可立即热切换',
        ),
        AppSwitch(
          label: tr('Pre-check other configs', ru: 'Предпроверка резервных конфигов', zh: '后台预检备用节点'),
          value: s.watchdogHotSwap,
          onChanged: (v) => s.update((s) => s.watchdogHotSwap = v),
        ),
      ),
      _Row(
        tr('Pre-check interval (seconds)', ru: 'Интервал предпроверки (сек)', zh: '预检间隔（秒）'),
        description: tr(
          '60–86400 seconds between background checks.',
          ru: '60–86400 секунд между фоновыми проверками.',
          zh: '后台预检间隔 60–86400 秒。',
        ),
        AppTextField(
          value: '${s.watchdogHotSwapIntervalSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 60, 86400),
          onCommit: (v) =>
              s.update((s) => s.watchdogHotSwapIntervalSeconds = int.parse(v)),
        ),
      ),
      _Row(
        tr('Only switch while direct link works', ru: 'Переключать только при живом интернете', zh: '仅在直连正常时切换'),
        description: tr(
          'Leave the current server alone if local internet is down',
          ru: 'Не менять сервер, если пропал локальный доступ в интернет',
          zh: '本地网络中断时保持当前节点不变',
        ),
        AppSwitch(
          label: tr('Only switch while direct link works', ru: 'Переключать только при живом интернете', zh: '仅在直连正常时切换'),
          value: s.watchdogRequireInternet,
          onChanged: (v) => s.update((s) => s.watchdogRequireInternet = v),
        ),
      ),
      _Row(
        tr('Cooldown between switches (seconds)', ru: 'Пауза между переключениями (сек)', zh: '切换冷却时间（秒）'),
        description: tr(
          '0–3600 seconds to wait before switching again.',
          ru: '0–3600 секунд ожидания перед повторным переключением.',
          zh: '再次切换前等待 0–3600 秒。',
        ),
        AppTextField(
          value: '${s.watchdogCooldownSeconds}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 0, 3600),
          onCommit: (v) =>
              s.update((s) => s.watchdogCooldownSeconds = int.parse(v)),
        ),
      ),
      _Row(
        tr('Configs tried per switch', ru: 'Конфигов на переключение', zh: '每次切换尝试节点数'),
        description: tr(
          'Max servers probed per switch (0 = all).',
          ru: 'Максимум проверяемых серверов за раз (0 = все).',
          zh: '每次切换最多探测的服务器数量（0 = 全部）。',
        ),
        AppTextField(
          value: '${s.watchdogCandidates}',
          width: 72,
          numeric: true,
          validator: (v) => _inRange(v, 0, 1000),
          onCommit: (v) => s.update((s) => s.watchdogCandidates = int.parse(v)),
        ),
      ),
    ], pinnedColumn: 0),
    _Section(tr('ROUTING', ru: 'МАРШРУТИЗАЦИЯ', zh: '路由'), [
      _Row(
        tr('Preset', ru: 'Профиль маршрутизации', zh: '路由预设'),
        PopupSelect<RoutingPreset>(
          values: RoutingPreset.values,
          selected: s.routingPreset,
          label: (p) => p.label,
          onChanged: (p) => s.update((s) => s.routingPreset = p),
        ),
      ),
      _Row(
        tr('Domain strategy', ru: 'Стратегия доменов', zh: '域名策略'),
        PopupSelect<DomainStrategy>(
          values: DomainStrategy.values,
          selected: s.domainStrategy,
          label: (d) => d.label,
          onChanged: (d) => s.update((s) => s.domainStrategy = d),
        ),
      ),
      _Row(
        tr('Block ads', ru: 'Блокировать рекламу', zh: '拦截广告'),
        description: 'geosite:category-ads-all',
        AppSwitch(
          label: tr('Block ads', ru: 'Блокировать рекламу', zh: '拦截广告'),
          value: s.blockAds,
          onChanged: (v) => s.update((s) => s.blockAds = v),
        ),
      ),
      if (app.supportsSplitTunneling)
        _Row(
          tr('Per-app split tunneling', ru: 'Раздельное туннелирование приложений', zh: '分应用代理'),
          description: switch (s.splitTunnelMode) {
            SplitTunnelMode.all => tr(
              'All apps routed through VPN',
              ru: 'Все приложения идут через VPN',
              zh: '所有应用均通过 VPN 路由',
            ),
            SplitTunnelMode.bypass => s.splitTunnelApps.isEmpty
                ? tr(
                    'All apps routed through VPN',
                    ru: 'Все приложения идут через VPN',
                    zh: '所有应用均通过 VPN 路由',
                  )
                : tr(
                    'Bypassing ${L10n.appCount(s.splitTunnelApps.length)}',
                    ru: 'В обход VPN: ${L10n.appCount(s.splitTunnelApps.length)}',
                    zh: '已绕过 ${L10n.appCount(s.splitTunnelApps.length)}',
                  ),
            SplitTunnelMode.only => s.splitTunnelApps.isEmpty
                ? tr(
                    'All apps routed through VPN',
                    ru: 'Все приложения идут через VPN',
                    zh: '所有应用均通过 VPN 路由',
                  )
                : tr(
                    'Proxying only ${L10n.appCount(s.splitTunnelApps.length)}',
                    ru: 'Через VPN только: ${L10n.appCount(s.splitTunnelApps.length)}',
                    zh: '仅代理 ${L10n.appCount(s.splitTunnelApps.length)}',
                  ),
          },
          SmallButton(
            label: tr('Configure…', ru: 'Настроить…', zh: '配置…'),
            onTap: () => showSplitTunnelDialog(context, app),
          ),
        ),
      _Row(
        tr('Custom rules', ru: 'Пользовательские правила', zh: '自定义规则'),
        description: s.customRuleCount == 0
            ? tr('No custom rules', ru: 'Нет правил', zh: '暂无自定义规则')
            : L10n.ruleCount(s.customRuleCount),
        SmallButton(
          label: tr('Edit rules…', ru: 'Правила…', zh: '编辑规则…'),
          onTap: () => showRoutingRulesDialog(context, s),
        ),
      ),
      _Row(
        tr('Apply rules to JSON profiles', ru: 'Применять правила к JSON-профилям', zh: '对 JSON 配置应用规则'),
        description: tr(
          'Prepend custom rules, AdBlock and bypass preset into subscription JSON configs',
          ru: 'Добавлять свои правила, AdBlock и обход в JSON-конфиги из подписок',
          zh: '将自定义规则、广告拦截和绕过预设注入订阅的 JSON 配置中',
        ),
        AppSwitch(
          label: tr('Apply rules to JSON profiles', ru: 'Применять правила к JSON-профилям', zh: '对 JSON 配置应用规则'),
          value: s.applyRoutingToJsonProfiles,
          onChanged: (v) => s.update((s) => s.applyRoutingToJsonProfiles = v),
        ),
      ),
      _Row(
        tr('Sniffing route-only', ru: 'Сниффинг только для маршрутизации', zh: '仅用于路由的流量探测'),
        description: tr(
          'Match domains for routing without rewriting destination IPs',
          ru: 'Определять домены для правил без подмены целевого IP',
          zh: '仅匹配域名以进行路由分流，不重写目标 IP',
        ),
        AppSwitch(
          label: tr('Sniffing route-only', ru: 'Сниффинг только для маршрутизации', zh: '仅用于路由的流量探测'),
          value: s.sniffingRouteOnly,
          onChanged: (v) => s.update((s) => s.sniffingRouteOnly = v),
        ),
      ),
    ]),
    _Section('DNS', [
      _Row(
        tr('Remote DNS', ru: 'Удалённый DNS', zh: '远程 DNS'),
        description: tr(
          'Resolved through the proxy',
          ru: 'Резолвится через прокси',
          zh: '通过代理解析',
        ),
        AppTextField(
          value: s.remoteDns,
          validator: (v) => v.isNotEmpty,
          onCommit: (v) => s.update((s) => s.remoteDns = v),
        ),
      ),
      _Row(
        tr('Direct DNS', ru: 'Прямой DNS', zh: '直连 DNS'),
        description: tr(
          'For direct routes',
          ru: 'Для прямых маршрутов',
          zh: '用于直连路由',
        ),
        AppTextField(
          value: s.directDns,
          validator: (v) => v.isNotEmpty,
          onCommit: (v) => s.update((s) => s.directDns = v),
        ),
      ),
      _Row(
        'FakeDNS',
        description: tr(
          'Faster first connection in TUN mode',
          ru: 'Ускоряет первое подключение в режиме TUN',
          zh: '加快 TUN 模式下的首次连接速度',
        ),
        AppSwitch(
          label: 'FakeDNS',
          value: s.fakeDns,
          onChanged: (v) => s.update((s) => s.fakeDns = v),
        ),
      ),
    ]),
    _Section(tr('LOCAL PROXY', ru: 'ЛОКАЛЬНЫЙ ПРОКСИ', zh: '本地代理'), [
      _Row(
        tr('SOCKS port', ru: 'Порт SOCKS', zh: 'SOCKS 端口'),
        AppTextField(
          width: 90,
          numeric: true,
          value: '${s.socksPort}',
          validator: (v) => _validPort(v, s.httpPort),
          onCommit: (v) => s.update((s) => s.socksPort = int.parse(v)),
        ),
      ),
      _Row(
        tr('HTTP port', ru: 'Порт HTTP', zh: 'HTTP 端口'),
        AppTextField(
          width: 90,
          numeric: true,
          value: '${s.httpPort}',
          validator: (v) => _validPort(v, s.socksPort),
          onCommit: (v) => s.update((s) => s.httpPort = int.parse(v)),
        ),
      ),
      _Row(
        tr('Allow connections from LAN', ru: 'Разрешить подключения из LAN', zh: '允许局域网连接'),
        description: tr(
          'Share the proxy with other devices',
          ru: 'Раздавать прокси другим устройствам в локальной сети',
          zh: '向局域网内的其他设备共享代理',
        ),
        AppSwitch(
          label: tr('Allow connections from LAN', ru: 'Разрешить подключения из LAN', zh: '允许局域网连接'),
          value: s.allowLan,
          onChanged: (v) => s.update((s) => s.allowLan = v),
        ),
      ),
      if (!_isMobile)
        _Row(
          tr('Shell proxy export', ru: 'Экспорт прокси для терминала', zh: '终端代理环境变量'),
          description: tr(
            'Copy http_proxy / https_proxy / all_proxy for terminal tools',
            ru: 'Скопировать http_proxy / https_proxy / all_proxy для консоли',
            zh: '复制适用于终端工具的 http_proxy / https_proxy / all_proxy 命令',
          ),
          SmallButton(
            label: tr('Copy export', ru: 'Копировать', zh: '复制命令'),
            onTap: () {
              final cmd = SystemProxy.shellExportCommand(
                httpPort: s.httpPort,
                socksPort: s.socksPort,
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
        ),
    ]),
    _Section(tr('CORE', ru: 'ЯДРО', zh: '核心'), [
      if (_isMobile)
        _Row(
          'Xray-core',
          Text(
            app.coreVersion != null
                ? 'v${app.coreVersion}'
                : tr('Bundled', ru: 'Встроено', zh: '已内置'),
            style: TextStyle(
              fontSize: 12,
              color: AppColors.onSurfaceVariant,
              fontFeatures: kTabular,
            ),
          ),
          description: tr(
            'Embedded libXray with bundled geoip.dat & geosite.dat',
            ru: 'Встроенный libXray с базами geoip.dat и geosite.dat',
            zh: '内置 libXray 以及 geoip.dat 和 geosite.dat 规则库',
          ),
        )
      else ...[
        _Row(
          'Xray-core',
          description: app.coreInstallProgress != null
              ? '${tr('Downloading…', ru: 'Загрузка…', zh: '正在下载…')} ${(app.coreInstallProgress! * 100).round()}%'
              : app.coreVersion != null
              ? '${tr('Installed:', ru: 'Установлено:', zh: '已安装：')} ${app.coreVersion}'
              : tr(
                  'Not installed — downloads automatically on first connect',
                  ru: 'Не установлено — загрузится автоматически при первом подключении',
                  zh: '未安装 — 首次连接时将自动下载',
                ),
          SmallButton(
            label: app.coreVersion == null
                ? tr('Install', ru: 'Установить', zh: '安装')
                : tr('Check for updates', ru: 'Проверить обновления', zh: '检查更新'),
            busy: _checkingCore || app.coreInstallProgress != null,
            onTap: _checkCore,
          ),
        ),
        _Row(
          tr('Geo files', ru: 'Базы Geo', zh: 'Geo 规则库'),
          description:
              'geoip.dat, geosite.dat · ${_ago(app.installer?.geoUpdatedAt)}',
          SmallButton(
            label: tr('Update', ru: 'Обновить', zh: '更新'),
            busy: app.updatingGeo,
            onTap: app.updateGeoFiles,
          ),
        ),
      ],
      _Row(
        tr('Log level', ru: 'Уровень логов', zh: '日志级别'),
        PopupSelect<CoreLogLevel>(
          values: CoreLogLevel.values,
          selected: s.logLevel,
          label: (l) => l.label,
          onChanged: (l) => s.update((s) => s.logLevel = l),
        ),
      ),
    ]),
    _Section(tr('APP', ru: 'ПРИЛОЖЕНИЕ', zh: '应用'), [
      if (app.supportsDynamicColor)
        _Row(
          tr('Material dynamic color', ru: 'Динамические цвета Material', zh: 'Material 动态配色'),
          description: tr(
            'Adapt app colors to your Android wallpaper (off keeps default cyan)',
            ru: 'Подстраивать цвета под обои Android (если выкл — стандартный бирюзовый)',
            zh: '根据 Android 壁纸调整主题颜色（关闭则保持默认青色）',
          ),
          AppSwitch(
            label: tr('Material dynamic color', ru: 'Динамические цвета Material', zh: 'Material 动态配色'),
            value: s.dynamicColor,
            onChanged: (v) => s.update((s) => s.dynamicColor = v),
          ),
        ),
      if (!_isMobile)
        _Row(
          tr('Rentgen version', ru: 'Версия Rentgen', zh: 'Rentgen 版本'),
          description: app.availableUpdate != null
              ? tr(
                  'Installed v${AppUpdater.currentVersion} · ${app.availableUpdate!.tag} available',
                  ru: 'Установлено v${AppUpdater.currentVersion} · доступна ${app.availableUpdate!.tag}',
                  zh: '已安装 v${AppUpdater.currentVersion} · 可更新至 ${app.availableUpdate!.tag}',
                )
              : tr(
                  'Installed v${AppUpdater.currentVersion}',
                  ru: 'Установлено v${AppUpdater.currentVersion}',
                  zh: '已安装 v${AppUpdater.currentVersion}',
                ),
          SmallButton(
            label: app.availableUpdate != null
                ? tr(
                    'Open ${app.availableUpdate!.tag}',
                    ru: 'Открыть ${app.availableUpdate!.tag}',
                    zh: '打开 ${app.availableUpdate!.tag}',
                  )
                : (app.checkingAppUpdate
                      ? tr('Checking…', ru: 'Проверка…', zh: '检查中…')
                      : tr('Check for updates', ru: 'Проверить обновления', zh: '检查更新')),
            busy: app.checkingAppUpdate,
            onTap: app.checkingAppUpdate ? null : _checkAppUpdate,
          ),
        ),
      if (!_isMobile)
        _Row(
          tr('Launch at login', ru: 'Запускать при входе в систему', zh: '开机自启'),
          AppSwitch(
            label: tr('Launch at login', ru: 'Запускать при входе в систему', zh: '开机自启'),
            value: s.launchAtLogin,
            onChanged: (v) => s.update((s) => s.launchAtLogin = v),
          ),
        ),
      if (!kIsWeb && Platform.isMacOS)
        _Row(
          tr('Show in menu bar', ru: 'Показывать в строке меню', zh: '在菜单栏显示'),
          description: tr(
            'Quick connect from the menu bar',
            ru: 'Быстрое подключение из строки меню',
            zh: '从菜单栏快速连接',
          ),
          AppSwitch(
            label: tr('Show in menu bar', ru: 'Показывать в строке меню', zh: '在菜单栏显示'),
            value: s.showInMenuBar,
            onChanged: (v) => s.update((s) => s.showInMenuBar = v),
          ),
        ),
      _Row(
        tr('Default server sort', ru: 'Сортировка серверов по умолчанию', zh: '默认服务器排序'),
        description: tr(
          'Initial order in Servers and Home picker',
          ru: 'Порядок списка на вкладке «Серверы» и на «Главной»',
          zh: '服务器列表和主页选择器的初始排序',
        ),
        PopupSelect<ServerSort>(
          values: ServerSort.values,
          selected: s.defaultServerSort,
          label: (sort) => sort.label,
          onChanged: (sort) => s.update((s) => s.defaultServerSort = sort),
        ),
      ),
      _Row(
        tr('Language', ru: 'Язык', zh: '语言'),
        PopupSelect<AppLanguage>(
          values: AppLanguage.values,
          selected: s.language,
          label: (l) => l.nativeName,
          onChanged: (l) => s.update((s) => s.language = l),
        ),
      ),
    ]),
    _Section(tr('SUBSCRIPTIONS', ru: 'ПОДПИСКИ', zh: '订阅'), [
      _Row(
        tr('Device ID (X-Hwid)', ru: 'ID устройства (X-Hwid)', zh: '设备 ID (X-Hwid)'),
        description: tr(
          'Used by the Happ header preset. Leave empty to generate.',
          ru: 'Используется пресетом заголовков Happ. Оставьте пустым для автогенерации.',
          zh: '用于 Happ 请求头预设，留空则自动生成。',
        ),
        AppTextField(
          value: s.deviceId,
          width: 170,
          validator: SettingsStore.isValidDeviceId,
          onCommit: (v) => s.update((s) => s.deviceId = v.trim().toLowerCase()),
        ),
      ),
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([s, app]),
      builder: (context, _) {
        final q = _query.trim().toLowerCase();
        final sections = [
          for (final sec in _sections())
            if (sec.title.toLowerCase().contains(q) ||
                sec.rows.any((r) => r.matches(q)))
              _Section(
                sec.title,
                sec.title.toLowerCase().contains(q)
                    ? sec.rows
                    : sec.rows.where((r) => r.matches(q)).toList(),
                pinnedColumn: q.isEmpty ? sec.pinnedColumn : null,
              ),
        ];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageToolbar(
              title: tr('Settings', ru: 'Настройки', zh: '设置'),
              search: SearchField(
                hint: tr(
                  'Search settings',
                  ru: 'Поиск настроек',
                  zh: '搜索设置',
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: sections.isEmpty
                  ? Center(
                      child: Text(
                        tr(
                          'No settings match',
                          ru: 'Настройки не найдены',
                          zh: '没有匹配的设置',
                        ),
                        style: TextStyle(fontSize: 13, color: AppColors.label),
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, c) {
                        const gap = 16.0, minCol = 420.0;
                        final cols = ((c.maxWidth - 40 + gap) / (minCol + gap))
                            .floor()
                            .clamp(1, 4);
                        final columns = List.generate(
                          cols,
                          (_) => <_Section>[],
                        );
                        final heights = List.filled(cols, 0);
                        for (final sec in sections) {
                          var best = 0;
                          if (sec.pinnedColumn != null &&
                              sec.pinnedColumn! < cols) {
                            best = sec.pinnedColumn!;
                          } else {
                            for (var i = 1; i < cols; i++) {
                              if (heights[i] < heights[best]) best = i;
                            }
                          }
                          columns[best].add(sec);
                          var est = 38;
                          for (final r in sec.rows) {
                            est += r.description == null ? 54 : 62;
                          }
                          heights[best] += est + gap.round();
                        }
                        return SingleChildScrollView(
                          padding: const EdgeInsets.all(20),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (var i = 0; i < cols; i++) ...[
                                if (i > 0) const SizedBox(width: gap),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (final (si, sec)
                                          in columns[i].indexed) ...[
                                        if (si > 0) const SizedBox(height: gap),
                                        _Card(section: sec),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.section});
  final _Section section;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.sidebar,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.sidebarBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: Text(
              section.title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: AppColors.primary,
              ),
            ),
          ),
          for (final r in section.rows)
            Container(
              key: ValueKey(r.title),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: AppColors2.toolbarBorder),
                ),
              ),
              child: LayoutBuilder(
                builder: (context, c) {
                  final labelBlock = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        r.title,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (r.description != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          r.description!,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.label,
                          ),
                        ),
                      ],
                    ],
                  );
                  if (c.maxWidth < 380 && r.control is! AppSwitch) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        labelBlock,
                        const SizedBox(height: 10),
                        r.control,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: labelBlock),
                      const SizedBox(width: 16),
                      r.control,
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
