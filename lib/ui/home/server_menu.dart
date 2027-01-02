import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_strings.dart';
import '../../models/server_sort.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/glass.dart';
import '../widgets/toolbar.dart';
import 'bottom_row.dart';

/// Dropdown that opens upward from the server picker.
class ServerMenu extends StatefulWidget {
  const ServerMenu({
    super.key,
    required this.link,
    required this.app,
    required this.anchorWidth,
    required this.onClose,
    required this.sort,
    required this.onSortChanged,
  });

  final LayerLink link;
  final AppController app;
  final double anchorWidth;
  final VoidCallback onClose;
  final ServerSort sort;
  final ValueChanged<ServerSort> onSortChanged;

  @override
  State<ServerMenu> createState() => _ServerMenuState();
}

class _ServerMenuState extends State<ServerMenu>
    with SingleTickerProviderStateMixin {
  late final AnimationController _in = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  )..forward();

  @override
  void dispose() {
    _in.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    await _in.reverse();
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = CurvedAnimation(parent: _in, curve: Curves.easeOutCubic);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
      child: Focus(
        autofocus: true,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _close,
              ),
            ),
            CompositedTransformFollower(
              link: widget.link,
              targetAnchor: Alignment.topLeft,
              followerAnchor: Alignment.bottomLeft,
              offset: const Offset(0, -8),
              child: Align(
                alignment: Alignment.bottomLeft,
                child: FadeTransition(
                  opacity: curve,
                  child: SlideTransition(
                    position: Tween(
                      begin: const Offset(0, 0.03),
                      end: Offset.zero,
                    ).animate(curve),
                    child: SizedBox(
                      width: widget.anchorWidth,
                      child: ListenableBuilder(
                        listenable: widget.app,
                        builder: (context, _) => _list(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _query = '';

  Widget _list() {
    final app = widget.app;
    final q = _query.toLowerCase();
    final matching = q.isEmpty
        ? app.servers
        : app.servers
              .where(
                (s) =>
                    s.name.toLowerCase().contains(q) ||
                    s.protocol.toLowerCase().contains(q) ||
                    app.sourceName(s).toLowerCase().contains(q),
              )
              .toList();
    final items = widget.sort.apply(matching);
    final selectedId = app.selected?.id;
    final autoSelected = app.isAutoSelected;
    final fastest = app.fastestServer;
    final showAutoRow =
        fastest != null &&
        (q.isEmpty ||
            'auto fastest'.contains(q) ||
            fastest.name.toLowerCase().contains(q));
    return Glass(
      color: AppColors.surfaceCardStrong,
      borderColor: AppColors.outlineStrong,
      padding: const EdgeInsets.all(6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
            child: Row(
              children: [
                SearchField(
                  hint: tr(
                    'Search ${app.servers.length} servers',
                    ru: 'Поиск (${app.servers.length})',
                    zh: '搜索 ${app.servers.length} 个服务器',
                  ),
                  width: 10000,
                  onChanged: (v) => setState(() => _query = v),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
            child: Row(
              children: [
                Text(
                  tr('Sort by', ru: 'Сортировка', zh: '排序方式'),
                  style: TextStyle(fontSize: 12, color: AppColors.label),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: PopupSelect<ServerSort>(
                    values: ServerSort.values,
                    selected: widget.sort,
                    label: (sort) => sort.label,
                    onChanged: widget.onSortChanged,
                  ),
                ),
              ],
            ),
          ),
          if (showAutoRow) ...[
            SizedBox(
              height: 48,
              child: Hoverable(
                key: const Key('server-menu-auto'),
                onTap: () {
                  app.selectAuto();
                  _close();
                },
                builder: (context, hover, _) => AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: autoSelected
                        ? AppColors.primary.withValues(alpha: 0.14)
                        : hover
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const AutoAvatar(size: 30),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tr(
                                'Auto — Fastest',
                                ru: 'Авто — Самый быстрый',
                                zh: '自动 — 最快',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: autoSelected
                                    ? AppColors.onPrimaryContainer
                                    : AppColors.onSurface,
                              ),
                            ),
                            Text(
                              tr(
                                'Fastest available · Via ${fastest.shortName}',
                                ru: 'Самый быстрый · Через ${fastest.shortName}',
                                zh: '最快可用 · 当前 ${fastest.shortName}',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: AppColors.label,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      PingChip(
                        server: fastest,
                        status: app.pingStatus(fastest.id),
                      ),
                      SizedBox(
                        width: 28,
                        child: autoSelected
                            ? Align(
                                alignment: Alignment.centerRight,
                                child: AppIcon(
                                  AppIcons.check,
                                  size: 16,
                                  color: AppColors.primary,
                                ),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Divider(
                height: 1,
                thickness: 1,
                color: AppColors2.rowDivider,
              ),
            ),
          ],
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: items.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      tr(
                        'No servers match',
                        ru: 'Ничего не найдено',
                        zh: '没有匹配的服务器',
                      ),
                      style: TextStyle(fontSize: 13, color: AppColors.label),
                    ),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemExtent: 48,
                    itemCount: items.length,
                    itemBuilder: (context, i) {
                      final s = items[i];
                      return Hoverable(
                        key: ValueKey(s.id),
                        onTap: () {
                          app.selectServer(s.id);
                          _close();
                        },
                        builder: (context, hover, _) {
                          final selected = !autoSelected && s.id == selectedId;
                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 120),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: selected
                                  ? AppColors.primary.withValues(alpha: 0.14)
                                  : hover
                                  ? Colors.white.withValues(alpha: 0.05)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                CountryAvatar(code: s.countryCode, size: 30),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        s.shortName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                          color: selected
                                              ? AppColors.onPrimaryContainer
                                              : AppColors.onSurface,
                                        ),
                                      ),
                                      Text(
                                        '${s.stack} · ${app.sourceName(s)}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: AppColors.label,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                PingChip(
                                  server: s,
                                  status: app.pingStatus(s.id),
                                ),
                                SizedBox(
                                  width: 28,
                                  child: selected
                                      ? Align(
                                          alignment: Alignment.centerRight,
                                          child: AppIcon(
                                            AppIcons.check,
                                            size: 16,
                                            color: AppColors.primary,
                                          ),
                                        )
                                      : null,
                                ),
                              ],
                            ),
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
