import 'package:material_ui/material_ui.dart';

import '../../core/android_core.dart';
import '../../l10n/app_strings.dart';
import '../../state/app_controller.dart';
import '../../state/settings.dart';
import '../../theme/tokens.dart';
import 'app_icon.dart';
import 'controls.dart';
import 'glass.dart';

/// Opens the Android per-app split tunneling dialog.
Future<void> showSplitTunnelDialog(BuildContext context, AppController app) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => _SplitTunnelDialog(app: app),
  );
}

class _SplitTunnelDialog extends StatefulWidget {
  const _SplitTunnelDialog({required this.app});
  final AppController app;

  @override
  State<_SplitTunnelDialog> createState() => _SplitTunnelDialogState();
}

class _SplitTunnelDialogState extends State<_SplitTunnelDialog> {
  late SplitTunnelMode _mode = widget.app.settings.splitTunnelMode;
  late final Set<String> _selected = widget.app.settings.splitTunnelApps.toSet();
  List<InstalledApp>? _apps;
  String _query = '';
  bool _showSystem = false;
  bool _selectedOnly = false;

  @override
  void initState() {
    super.initState();
    _loadApps();
  }

  Future<void> _loadApps() async {
    final loaded = await widget.app.installedAndroidApps();
    if (!mounted) return;
    // Pin already-selected apps to the top on open so active rules are clear.
    final sorted = [...loaded]
      ..sort((a, b) {
        final sa = _selected.contains(a.packageName);
        final sb = _selected.contains(b.packageName);
        if (sa != sb) return sa ? -1 : 1;
        return a.label.toLowerCase().compareTo(b.label.toLowerCase());
      });
    setState(() => _apps = sorted);
  }

  List<InstalledApp> _filtered() {
    final list = _apps ?? const [];
    final q = _query.trim().toLowerCase();
    return [
      for (final a in list)
        if ((_showSystem || !a.isSystem || _selected.contains(a.packageName)) &&
            (!_selectedOnly || _selected.contains(a.packageName)) &&
            (q.isEmpty ||
                a.label.toLowerCase().contains(q) ||
                a.packageName.toLowerCase().contains(q)))
          a,
    ];
  }

  void _toggle(String pkg) {
    setState(() {
      if (!_selected.remove(pkg)) {
        _selected.add(pkg);
      }
      if (_mode == SplitTunnelMode.all && _selected.isNotEmpty) {
        _mode = SplitTunnelMode.bypass;
      }
    });
  }

  void _save() {
    final sortedPkgs = _selected.toList()..sort();
    final effectiveMode =
        (_mode != SplitTunnelMode.all && sortedPkgs.isEmpty)
        ? SplitTunnelMode.all
        : _mode;
    widget.app.settings.update((s) {
      s.splitTunnelMode = effectiveMode;
      s.splitTunnelApps = sortedPkgs;
    });
    Navigator.of(context).pop();
  }

  String _summary() {
    final n = _selected.length;
    return switch (_mode) {
      SplitTunnelMode.all => tr(
        'All apps routed through VPN',
        ru: 'Все приложения идут через VPN',
        zh: '所有应用均通过 VPN 路由',
      ),
      SplitTunnelMode.bypass => n == 0
          ? tr(
              'Select apps to bypass the VPN',
              ru: 'Выберите приложения для работы в обход VPN',
              zh: '选择要绕过 VPN 的应用',
            )
          : tr(
              '${L10n.appCount(n)} bypassed (direct)',
              ru: 'В обход VPN (напрямую): ${L10n.appCount(n)}',
              zh: '已绕过 ${L10n.appCount(n)}（直连）',
            ),
      SplitTunnelMode.only => n == 0
          ? tr(
              'Select apps to route through the VPN',
              ru: 'Выберите приложения для работы через VPN',
              zh: '选择要通过 VPN 路由的应用',
            )
          : tr(
              'Only ${L10n.appCount(n)} routed through VPN',
              ru: 'Через VPN только: ${L10n.appCount(n)}',
              zh: '仅 ${L10n.appCount(n)} 通过 VPN 路由',
            ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filtered();
    final media = MediaQuery.sizeOf(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final availableHeight =
        media.height - viewInsets.bottom - viewPadding.top - 24;
    final dialogWidth = (media.width - 32).clamp(300.0, 560.0);
    final dialogHeight = availableHeight.clamp(260.0, 640.0);

    return AnimatedPadding(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(
        top: viewPadding.top,
        bottom: viewInsets.bottom,
      ),
      child: Center(
        child: Material(
          color: Colors.transparent,
          child: SizedBox(
            width: dialogWidth,
            height: dialogHeight,
            child: Glass(
            color: AppColors.surfaceCardStrong,
            borderColor: AppColors.outlineStrong,
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr(
                          'Per-app split tunneling',
                          ru: 'Раздельное туннелирование приложений',
                          zh: '分应用代理',
                        ),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Hoverable(
                      onTap: () => Navigator.of(context).pop(),
                      builder: (context, hover, _) => Padding(
                        padding: const EdgeInsets.all(4),
                        child: AppIcon(
                          AppIcons.close,
                          size: 16,
                          color: hover
                              ? AppColors.onSurface
                              : AppColors.label,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Segmented<SplitTunnelMode>(
                  values: SplitTunnelMode.values,
                  selected: _mode,
                  label: (m) => m.label,
                  onChanged: (m) => setState(() => _mode = m),
                ),
                const SizedBox(height: 10),
                Text(
                  _summary(),
                  style: TextStyle(fontSize: 12, color: AppColors.label),
                ),
                const SizedBox(height: 10),
                TextField(
                  onChanged: (v) => setState(() => _query = v),
                  style: TextStyle(fontSize: 13, color: AppColors.onSurface),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: tr(
                      'Search apps or package name…',
                      ru: 'Поиск приложений или пакета…',
                      zh: '搜索应用或包名…',
                    ),
                    hintStyle: TextStyle(
                      fontSize: 13,
                      color: AppColors.sectionLabel,
                    ),
                    prefixIcon: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: AppIcon(
                        AppIcons.search,
                        size: 15,
                        color: AppColors.sectionLabel,
                      ),
                    ),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 34,
                    ),
                    filled: true,
                    fillColor: AppColors2.consoleBg,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: AppColors.outline),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: AppColors.outline),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: AppColors.primary),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _FilterChip(
                      label: tr('System apps', ru: 'Системные', zh: '系统应用'),
                      active: _showSystem,
                      onTap: () => setState(() => _showSystem = !_showSystem),
                    ),
                    _FilterChip(
                      label:
                          '${tr('Selected', ru: 'Выбранные', zh: '已选')} (${_selected.length})',
                      active: _selectedOnly,
                      onTap: () =>
                          setState(() => _selectedOnly = !_selectedOnly),
                    ),
                    if (_selected.isNotEmpty)
                      _FilterChip(
                        label: tr('Clear', ru: 'Очистить', zh: '清除'),
                        active: false,
                        onTap: () => setState(() => _selected.clear()),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: AppColors2.tableBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.outline),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: _apps == null
                        ? Center(
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.primary,
                              ),
                            ),
                          )
                        : visible.isEmpty
                        ? Center(
                            child: Text(
                              tr(
                                'No matching apps',
                                ru: 'Приложения не найдены',
                                zh: '没有匹配的应用',
                              ),
                              style: TextStyle(
                                fontSize: 13,
                                color: AppColors.label,
                              ),
                            ),
                          )
                        : ListView.separated(
                            itemCount: visible.length,
                            separatorBuilder: (_, _) =>
                                Divider(height: 1, color: AppColors2.rowDivider),
                            itemBuilder: (_, i) {
                              final app = visible[i];
                              final picked = _selected.contains(app.packageName);
                              return _AppRow(
                                app: app,
                                selected: picked,
                                onTap: () => _toggle(app.packageName),
                              );
                            },
                          ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SmallButton(
                      label: tr('Cancel', ru: 'Отмена', zh: '取消'),
                      onTap: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    Hoverable(
                      onTap: _save,
                      builder: (context, hover, _) => Container(
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: hover
                              ? AppColors.onPrimaryContainer
                              : AppColors.primary,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          tr('Save', ru: 'Сохранить', zh: '保存'),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.active,
    required this.onTap,
  });
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Hoverable(
      onTap: onTap,
      builder: (context, hover, _) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active
              ? AppColors2.segmentSelected
              : (hover ? AppColors2.fieldBg : AppColors2.consoleBg),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: active
                ? AppColors.primary.withValues(alpha: 0.45)
                : AppColors.outline,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active
                ? AppColors2.onSegmentSelected
                : AppColors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({
    required this.app,
    required this.selected,
    required this.onTap,
  });
  final InstalledApp app;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final initial = app.label.isNotEmpty ? app.label[0].toUpperCase() : '?';
    return Hoverable(
      onTap: onTap,
      builder: (context, hover, _) => Container(
        color: selected
            ? AppColors.primaryContainer.withValues(alpha: 0.22)
            : (hover ? Colors.white.withValues(alpha: 0.03) : Colors.transparent),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? AppColors.primaryContainer
                    : AppColors2.avatarSmall,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: selected
                      ? AppColors.primary.withValues(alpha: 0.5)
                      : AppColors.outline,
                ),
              ),
              child: Text(
                initial,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: selected
                      ? AppColors.onPrimaryContainer
                      : AppColors.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    app.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: AppColors.onSurface,
                    ),
                  ),
                  Text(
                    app.packageName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: kMono.copyWith(
                      fontSize: 10.5,
                      color: AppColors.sectionLabel,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? AppColors.primary : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: selected ? AppColors.primary : AppColors.outlineStrong,
                ),
              ),
              child: selected
                  ? AppIcon(
                      AppIcons.check,
                      size: 13,
                      strokeWidth: 2.6,
                      color: AppColors.onPrimary,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
