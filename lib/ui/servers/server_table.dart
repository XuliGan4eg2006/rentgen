import 'package:material_ui/material_ui.dart';

import '../../l10n/app_strings.dart';
import '../../models/server.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/glass.dart';
import '../widgets/ping.dart';

const _minTableWidth = 740.0;

/// Column layout shared by the header and rows.
class _Cols extends StatelessWidget {
  const _Cols({required this.cells, this.height = 44});
  final List<Widget>
  cells; // dot, name, protocol, transport, security, address, ping, actions
  final double height;

  @override
  Widget build(BuildContext context) {
    Widget pad(Widget w, {double l = 10, double r = 10}) => Padding(
      padding: EdgeInsets.only(left: l, right: r),
      child: w,
    );
    return SizedBox(
      height: height,
      child: Row(
        children: [
          SizedBox(width: 26, child: pad(cells[0], l: 12, r: 0)),
          Expanded(flex: 50, child: pad(cells[1])),
          Expanded(flex: 30, child: pad(cells[2])),
          Expanded(flex: 28, child: pad(cells[3])),
          Expanded(flex: 30, child: pad(cells[4])),
          Expanded(flex: 50, child: pad(cells[5])),
          SizedBox(width: 100, child: pad(cells[6])),
          SizedBox(width: 68, child: pad(cells[7], l: 2, r: 8)),
        ],
      ),
    );
  }
}

class ServerTable extends StatelessWidget {
  const ServerTable({
    super.key,
    required this.app,
    required this.rows,
    required this.inspectedId,
    required this.onInspect,
    required this.onActivate,
    required this.onCopyLink,
    required this.onShowQr,
    required this.onDelete,
    required this.onEdit,
  });

  final AppController app;
  final List<Server> rows;
  final String? inspectedId;
  final ValueChanged<Server> onInspect;
  final ValueChanged<Server> onActivate;
  final ValueChanged<Server> onCopyLink;
  final ValueChanged<Server> onShowQr;
  final ValueChanged<Server> onDelete;
  final ValueChanged<Server> onEdit;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final boundedHeight = c.maxHeight.isFinite;
        Widget header(String t, {bool right = false}) => Align(
          alignment: right ? Alignment.centerRight : Alignment.centerLeft,
          child: Text(
            t,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
              color: AppColors.sectionLabel,
            ),
          ),
        );

        final compact = c.maxWidth < _minTableWidth;
        final body = rows.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: Text(
                    tr(
                      'No servers match',
                      ru: 'Ничего не найдено',
                      zh: '没有匹配的服务器',
                    ),
                    style: TextStyle(fontSize: 13, color: AppColors.label),
                  ),
                ),
              )
            : ListView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                physics: boundedHeight
                    ? null
                    : const NeverScrollableScrollPhysics(),
                itemCount: rows.length,
                itemBuilder: (context, i) => _ServerRow(
                  key: ValueKey(rows[i].id),
                  server: rows[i],
                  compact: compact,
                  last: i == rows.length - 1,
                  inspected: rows[i].id == inspectedId,
                  active: rows[i].id == app.selected?.id,
                  connected: app.isConnected,
                  pingStatus: app.pingStatus(rows[i].id),
                  onTap: () => onInspect(rows[i]),
                  onDoubleTap: () => onActivate(rows[i]),
                  onStar: () => app.toggleFavorite(rows[i].id),
                  menu: [
                    AppMenuItem(
                      label: rows[i].id == app.selected?.id && app.isConnected
                          ? tr('Connected', ru: 'Подключено', zh: '已连接')
                          : tr('Connect', ru: 'Подключиться', zh: '连接'),
                      icon: AppIcons.power,
                      onTap: rows[i].id == app.selected?.id && app.isConnected
                          ? null
                          : () => onActivate(rows[i]),
                    ),
                    AppMenuItem(
                      label: tr(
                        'Test latency',
                        ru: 'Проверить задержку',
                        zh: '测试延迟',
                      ),
                      icon: AppIcons.bolt,
                      onTap: app.testingLatency
                          ? null
                          : () => app.testLatency([rows[i].id]),
                    ),
                    AppMenuItem(
                      label: tr('Copy link', ru: 'Копировать ссылку', zh: '复制链接'),
                      icon: AppIcons.copy,
                      onTap: () => onCopyLink(rows[i]),
                    ),
                    AppMenuItem(
                      label: tr('QR code', ru: 'QR-код', zh: '二维码'),
                      icon: AppIcons.qr,
                      onTap: () => onShowQr(rows[i]),
                    ),
                    AppMenuItem(
                      label: tr('Edit config', ru: 'Редактировать', zh: '编辑配置'),
                      icon: AppIcons.edit,
                      onTap: () => onEdit(rows[i]),
                    ),
                    AppMenuItem(
                      label: tr('Delete', ru: 'Удалить', zh: '删除'),
                      icon: AppIcons.trash,
                      destructive: true,
                      onTap: () => onDelete(rows[i]),
                    ),
                  ],
                ),
              );

        final table = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact)
              Container(
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: AppColors.sidebarBorder),
                  ),
                ),
                child: _Cols(
                  height: 32,
                  cells: [
                    const SizedBox(),
                    header(tr('NAME', ru: 'ИМЯ', zh: '名称')),
                    header(tr('PROTOCOL', ru: 'ПРОТОКОЛ', zh: '协议')),
                    header(tr('TRANSPORT', ru: 'ТРАНСПОРТ', zh: '传输')),
                    header(tr('SECURITY', ru: 'ЗАЩИТА', zh: '安全')),
                    header(tr('ADDRESS', ru: 'АДРЕС', zh: '地址')),
                    header(tr('PING', ru: 'ПИНГ', zh: '延迟'), right: true),
                    const SizedBox(),
                  ],
                ),
              ),
            Flexible(child: body),
          ],
        );

        return Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: AppColors2.tableBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.sidebarBorder),
          ),
          child: table,
        );
      },
    );
  }
}

class _ServerRow extends StatefulWidget {
  const _ServerRow({
    super.key,
    required this.server,
    required this.compact,
    required this.last,
    required this.inspected,
    required this.active,
    required this.connected,
    required this.pingStatus,
    required this.onTap,
    required this.onDoubleTap,
    required this.onStar,
    required this.menu,
  });

  final Server server;
  final bool compact;
  final bool last;
  final bool inspected;
  final bool active;
  final bool connected;
  final PingStatus pingStatus;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onStar;
  final List<AppMenuItem> menu;

  @override
  State<_ServerRow> createState() => _ServerRowState();
}

class _ServerRowState extends State<_ServerRow> {
  bool _hover = false;
  DateTime? _lastTap;

  // Manual double-click detection keeps single clicks instant.
  void _handleTap() {
    final now = DateTime.now();
    final isDouble =
        _lastTap != null &&
        now.difference(_lastTap!) < const Duration(milliseconds: 350);
    _lastTap = isDouble ? null : now;
    widget.onTap();
    if (isDouble) widget.onDoubleTap();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.server;
    final cell = TextStyle(fontSize: 13, color: AppColors.onSurfaceVariant);
    Widget text(String t, [TextStyle? style]) => Text(
      t,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style ?? cell,
    );

    final activeDot = widget.active
        ? (widget.connected
              ? const StatusDot(on: true)
              : Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppColors.disabledPin,
                      width: 1.5,
                    ),
                  ),
                ))
        : const SizedBox();

    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        _RowIconButton(
          tooltip: s.favorite
              ? tr(
                  'Remove from favorites',
                  ru: 'Убрать из избранного',
                  zh: '取消收藏',
                )
              : tr('Add to favorites', ru: 'В избранное', zh: '添加到收藏'),
          onTap: widget.onStar,
          child: AppIcon(
            AppIcons.star,
            size: 16,
            filled: s.favorite,
            color: s.favorite ? AppColors2.warning : AppColors.disabledDot,
          ),
        ),
        const SizedBox(width: 2),
        AppMenu(
          alignRight: true,
          minWidth: 170,
          items: widget.menu,
          builder: (context, open, toggle) => _RowIconButton(
            tooltip: 'More actions for ${s.name}',
            onTap: toggle,
            forceHover: open,
            child: AppIcon(
              AppIcons.more,
              size: 16,
              color: AppColors.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );

    final rowContent = widget.compact
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                if (widget.active) ...[activeDot, const SizedBox(width: 8)],
                Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors2.avatarSmall,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    s.countryCode ?? '··',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.onPrimaryContainer,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      text(
                        s.shortName,
                        TextStyle(
                          fontSize: 13.5,
                          color: AppColors.onSurface,
                          fontWeight: widget.active
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      text(
                        '${s.stack} · ${s.endpoint}',
                        TextStyle(fontSize: 11.5, color: AppColors.label),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                PingIndicator(
                  server: s,
                  status: widget.pingStatus,
                  fontSize: 12,
                ),
                const SizedBox(width: 4),
                actions,
              ],
            ),
          )
        : _Cols(
            cells: [
              Align(alignment: Alignment.centerLeft, child: activeDot),
              Row(
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors2.avatarSmall,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      s.countryCode ?? '··',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppColors.onPrimaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: text(
                      s.shortName,
                      TextStyle(
                        fontSize: 13,
                        color: AppColors.onSurface,
                        fontWeight: widget.active
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              Align(alignment: Alignment.centerLeft, child: text(s.protocol)),
              Align(alignment: Alignment.centerLeft, child: text(s.transport)),
              Align(alignment: Alignment.centerLeft, child: text(s.security)),
              Align(
                alignment: Alignment.centerLeft,
                child: text(
                  s.endpoint,
                  kMono.copyWith(fontSize: 12, color: AppColors.label),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: PingIndicator(server: s, status: widget.pingStatus),
              ),
              actions,
            ],
          );

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _handleTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            color: widget.inspected
                ? AppColors.primary.withValues(alpha: 0.10)
                : _hover
                ? Colors.white.withValues(alpha: 0.03)
                : Colors.transparent,
            border: widget.last
                ? null
                : Border(
                    bottom: BorderSide(color: AppColors2.rowDivider),
                  ),
          ),
          child: rowContent,
        ),
      ),
    );
  }
}

class _RowIconButton extends StatelessWidget {
  const _RowIconButton({
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.forceHover = false,
  });

  final String tooltip;
  final VoidCallback onTap;
  final Widget child;
  final bool forceHover;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Hoverable(
        onTap: onTap,
        builder: (context, hover, _) => AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            color: hover || forceHover
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.transparent,
          ),
          child: child,
        ),
      ),
    );
  }
}
