import 'package:material_ui/material_ui.dart';

import '../../l10n/app_strings.dart';
import '../../models/server.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../home/bottom_row.dart' show CountryAvatar;
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/glass.dart';
import '../widgets/ping.dart';

/// Right-hand panel with the inspected server's settings and actions.
class ServerDetails extends StatefulWidget {
  const ServerDetails({
    super.key,
    required this.app,
    required this.server,
    required this.onCopyLink,
    required this.onShowQr,
    required this.onEdit,
    required this.onDelete,
  });

  final AppController app;
  final Server server;
  final VoidCallback onCopyLink;
  final VoidCallback onShowQr;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  State<ServerDetails> createState() => _ServerDetailsState();
}

class _ServerDetailsState extends State<ServerDetails> {
  bool _reveal = false;

  @override
  void didUpdateWidget(ServerDetails old) {
    super.didUpdateWidget(old);
    if (old.server.id != widget.server.id) _reveal = false;
  }

  String _secret(String v, int start, int end, {String? shape}) {
    if (_reveal) return v;
    if (v.length <= start + end) {
      return '${v.substring(0, v.length.clamp(0, 2))}••';
    }
    return '${v.substring(0, start)}${shape ?? '••••••••'}${v.substring(v.length - end)}';
  }

  String _mask(String key, String v) => switch (key) {
    'UUID' => _secret(v, 4, 4, shape: '••••-••••-'),
    'Short ID' => _secret(v, 4, 0, shape: '••'),
    'Password' => _secret(v, 2, 2),
    _ => _secret(v, 4, 3),
  };

  @override
  Widget build(BuildContext context) {
    final s = widget.server;
    final app = widget.app;
    final isActive = app.selected?.id == s.id;
    final rows = [
      for (final (k, v, secret) in s.details)
        (k, secret ? _mask(k, v) : v, secret),
    ];

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.sidebar,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.sidebarBorder),
      ),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        layoutBuilder: (cur, prev) =>
            Stack(alignment: Alignment.topCenter, children: [...prev, ?cur]),
        child: Column(
          key: ValueKey(s.id),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CountryAvatar(code: s.countryCode),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.shortName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        s.stack,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.label,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                PingIndicator(server: s, status: app.pingStatus(s.id)),
              ],
            ),
            const SizedBox(height: 14),
            _ConnectButton(app: app, server: s, isActive: isActive),
            const SizedBox(height: 14),
            for (final (i, r) in rows.indexed)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 9),
                decoration: BoxDecoration(
                  border: i == rows.length - 1
                      ? null
                      : Border(
                          bottom: BorderSide(color: AppColors2.toolbarBorder),
                        ),
                ),
                child: Row(
                  children: [
                    Text(
                      r.$1,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.label,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: r.$3
                          ? Tooltip(
                              message: _reveal
                                  ? tr('Hide secrets', ru: 'Скрыть секреты', zh: '隐藏密钥')
                                  : tr(
                                      'Click to reveal',
                                      ru: 'Нажмите, чтобы показать',
                                      zh: '点击显示',
                                    ),
                              child: GestureDetector(
                                onTap: () => setState(() => _reveal = !_reveal),
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: _value(r.$2),
                                ),
                              ),
                            )
                          : SelectionArea(child: _value(r.$2)),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: IconLabelButton(
                    icon: AppIcons.edit,
                    label: tr('Edit', ru: 'Изменить', zh: '编辑'),
                    onTap: widget.onEdit,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: IconLabelButton(
                    icon: AppIcons.qr,
                    label: tr('QR code', ru: 'QR-код', zh: '二维码'),
                    onTap: widget.onShowQr,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: IconLabelButton(
                    icon: AppIcons.copy,
                    label: tr('Copy link', ru: 'Ссылка', zh: '复制链接'),
                    onTap: widget.onCopyLink,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            IconLabelButton(
              icon: AppIcons.trash,
              label: tr('Delete server', ru: 'Удалить сервер', zh: '删除服务器'),
              color: AppColors2.error,
              outlined: false,
              onTap: widget.onDelete,
            ),
          ],
        ),
      ),
    );
  }

  Widget _value(String v) => Text(
    v,
    textAlign: TextAlign.right,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: kMono.copyWith(fontSize: 12, color: AppColors.onSurface),
  );
}

class _ConnectButton extends StatelessWidget {
  const _ConnectButton({
    required this.app,
    required this.server,
    required this.isActive,
  });
  final AppController app;
  final Server server;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final status = isActive ? app.status : ConnectionStatus.disconnected;
    final glowing =
        status == ConnectionStatus.connected ||
        status == ConnectionStatus.disconnecting;
    final busy = isActive && app.isBusy;
    final label = switch (status) {
      ConnectionStatus.connected => tr(
        'Disconnect',
        ru: 'Отключиться',
        zh: '断开连接',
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
      ConnectionStatus.disconnected => app.isConnected
          ? tr(
              'Switch to this server',
              ru: 'Переключиться на этот сервер',
              zh: '切换到此服务器',
            )
          : tr('Connect', ru: 'Подключиться', zh: '连接'),
    };
    final fg = glowing ? AppColors.onPrimaryContainer : AppColors.onPrimary;

    return Hoverable(
      onTap: busy || (app.isBusy && !isActive)
          ? null
          : () => glowing ? app.disconnect() : app.connectTo(server.id),
      builder: (context, hover, press) => AnimatedScale(
        scale: press ? 0.98 : 1,
        duration: const Duration(milliseconds: 100),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          height: 44,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.primary),
            color: glowing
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
                  alpha: glowing ? 0.35 : 0.22,
                ),
                blurRadius: 18,
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              busy
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: fg,
                      ),
                    )
                  : AppIcon(
                      AppIcons.power,
                      size: 16,
                      strokeWidth: 2.2,
                      color: fg,
                    ),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
