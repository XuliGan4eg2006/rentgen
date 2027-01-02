import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../l10n/app_strings.dart';
import '../../state/settings.dart';
import '../../theme/tokens.dart';
import 'app_icon.dart';
import 'controls.dart';
import 'glass.dart';

/// Opens a dialog to add, toggle, and delete custom Xray routing rules.
Future<void> showRoutingRulesDialog(
  BuildContext context,
  SettingsStore settings,
) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    barrierColor: Colors.black.withValues(alpha: 0.45),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (context, _, _) =>
        Center(child: _RoutingRulesDialog(settings: settings)),
    transitionBuilder: (context, a, _, child) {
      final c = CurvedAnimation(parent: a, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: c,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(c),
          child: child,
        ),
      );
    },
  );
}

class _RoutingRulesDialog extends StatefulWidget {
  const _RoutingRulesDialog({required this.settings});
  final SettingsStore settings;

  @override
  State<_RoutingRulesDialog> createState() => _RoutingRulesDialogState();
}

class _RoutingRulesDialogState extends State<_RoutingRulesDialog> {
  final _controller = TextEditingController();
  RuleAction _action = RuleAction.direct;
  RuleMatchType _matchType = RuleMatchType.domain;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    final pattern = _controller.text.trim();
    if (pattern.isEmpty) {
      setState(() => _error = 'Enter a domain, IP, CIDR, or geosite/geoip tag');
      return;
    }
    if (pattern.contains(RegExp(r'\s'))) {
      setState(() => _error = 'Patterns cannot contain spaces');
      return;
    }
    final id =
        '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
        '${Random().nextInt(1 << 16).toRadixString(36)}';
    final rule = CustomRule(
      id: id,
      action: _action,
      matchType: _matchType,
      pattern: pattern,
    );
    widget.settings.update((s) {
      s.customRules = [...s.customRules, rule];
    });
    _controller.clear();
    setState(() => _error = null);
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 560),
        child: Glass(
          color: AppColors.surfaceCardStrong,
          borderColor: AppColors.outlineStrong,
          padding: const EdgeInsets.all(20),
          child: ListenableBuilder(
            listenable: settings,
            builder: (context, _) {
              final rules = settings.customRules;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tr(
                                'Custom Routing Rules',
                                ru: 'Пользовательские правила маршрутизации',
                                zh: '自定义路由规则',
                              ),
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              tr(
                                'Evaluated top to bottom before default and catch-all rules',
                                ru: 'Применяются сверху вниз перед стандартными правилами',
                                zh: '按从上到下顺序在默认规则之前匹配',
                              ),
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.label,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Hoverable(
                        onTap: () => Navigator.pop(context),
                        builder: (context, hover, _) => Container(
                          width: 28,
                          height: 28,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(7),
                            color: hover
                                ? Colors.white.withValues(alpha: 0.08)
                                : Colors.transparent,
                          ),
                          child: AppIcon(
                            AppIcons.close,
                            size: 16,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      PopupSelect<RuleAction>(
                        values: RuleAction.values,
                        selected: _action,
                        label: (a) => a.label,
                        onChanged: (a) => setState(() => _action = a),
                      ),
                      const SizedBox(width: 8),
                      PopupSelect<RuleMatchType>(
                        values: RuleMatchType.values,
                        selected: _matchType,
                        label: (m) => m.label,
                        onChanged: (m) => setState(() => _matchType = m),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: SizedBox(
                          height: 30,
                          child: TextField(
                            controller: _controller,
                            onSubmitted: (_) => _add(),
                            style: kMono.copyWith(
                              fontSize: 12,
                              color: AppColors.onSurface,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              hintText: _matchType == RuleMatchType.domain
                                  ? 'example.com or geosite:ru'
                                  : '192.168.1.0/24 or geoip:ru',
                              hintStyle: TextStyle(
                                fontSize: 12,
                                color: AppColors.sectionLabel,
                              ),
                              filled: true,
                              fillColor: AppColors2.fieldBg,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(7),
                                borderSide: BorderSide(
                                  color: AppColors.outline,
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(7),
                                borderSide: BorderSide(
                                  color: AppColors.outline,
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(7),
                                borderSide: BorderSide(
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SmallButton(
                        label: tr('Add', ru: 'Добавить', zh: '添加'),
                        onTap: _add,
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors2.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Flexible(
                    child: rules.isEmpty
                        ? Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: AppColors2.consoleBg,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppColors.outline),
                            ),
                            child: Text(
                              tr(
                                'No custom rules yet. Add domains (e.g. sberbank.ru, full:api.example.com, keyword:corp) or IPs/CIDRs above.',
                                ru: 'Пользовательских правил пока нет. Добавьте домены (например, sberbank.ru, full:api.example.com, keyword:corp) или IP/CIDR выше.',
                                zh: '暂无自定义规则。请在上方添加域名（例如 example.com、full:api.example.com、keyword:corp）或 IP/CIDR。',
                              ),
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.label,
                              ),
                            ),
                          )
                        : Container(
                            decoration: BoxDecoration(
                              color: AppColors2.consoleBg,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppColors.outline),
                            ),
                            child: ListView.separated(
                              shrinkWrap: true,
                              itemCount: rules.length,
                              separatorBuilder: (_, _) => Container(
                                height: 1,
                                color: AppColors2.rowDivider,
                              ),
                              itemBuilder: (context, i) {
                                final r = rules[i];
                                final actionColor = switch (r.action) {
                                  RuleAction.proxy => AppColors.primary,
                                  RuleAction.direct => AppColors.onSurfaceVariant,
                                  RuleAction.block => AppColors2.error,
                                };
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 7,
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 54,
                                        alignment: Alignment.center,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: actionColor.withValues(
                                            alpha: 0.14,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                          border: Border.all(
                                            color: actionColor.withValues(
                                              alpha: 0.35,
                                            ),
                                          ),
                                        ),
                                        child: Text(
                                          r.action.label,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: actionColor,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              r.pattern,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: kMono.copyWith(
                                                fontSize: 12,
                                                color: r.enabled
                                                    ? AppColors.onSurface
                                                    : AppColors.sectionLabel,
                                              ),
                                            ),
                                            Text(
                                              r.matchType.label,
                                              style: TextStyle(
                                                fontSize: 10,
                                                color: AppColors.sectionLabel,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      AppSwitch(
                                        label: 'Enable ${r.pattern}',
                                        value: r.enabled,
                                        onChanged: (v) => settings.update((s) {
                                          s.customRules = [
                                            for (final item in s.customRules)
                                              if (item.id == r.id)
                                                item.copyWith(enabled: v)
                                              else
                                                item,
                                          ];
                                        }),
                                      ),
                                      const SizedBox(width: 6),
                                      Hoverable(
                                        onTap: () => settings.update((s) {
                                          s.customRules = s.customRules
                                              .where((item) => item.id != r.id)
                                              .toList();
                                        }),
                                        builder: (context, hover, _) =>
                                            Container(
                                              width: 26,
                                              height: 26,
                                              alignment: Alignment.center,
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                                color: hover
                                                    ? AppColors2.error
                                                          .withValues(
                                                            alpha: 0.14,
                                                          )
                                                    : Colors.transparent,
                                              ),
                                              child: AppIcon(
                                                AppIcons.trash,
                                                size: 14,
                                                color: hover
                                                    ? AppColors2.error
                                                    : AppColors.sectionLabel,
                                              ),
                                            ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
