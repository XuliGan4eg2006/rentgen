import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../theme/tokens.dart';
import 'app_icon.dart';
import 'glass.dart';

/// Segmented control: 3 px padded track, selected segment in #334A50.
class Segmented<T> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onChanged,
  });

  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.toolbarButton,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: AppColors.outline),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, v) in values.indexed) ...[
              if (i > 0) const SizedBox(width: 2),
              Semantics(
                button: true,
                selected: v == selected,
                child: Hoverable(
                  onTap: () => onChanged(v),
                  builder: (context, hover, _) {
                    final on = v == selected;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      height: 28,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        color: on
                            ? AppColors2.segmentSelected
                            : hover
                            ? Colors.white.withValues(alpha: 0.05)
                            : Colors.transparent,
                      ),
                      child: Text(
                        label(v),
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                          color: on
                              ? AppColors2.onSegmentSelected
                              : AppColors.onSurfaceVariant,
                          fontFeatures: kTabular,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 38×22 switch with a cyan glowing track when on.
class AppSwitch extends StatelessWidget {
  const AppSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.label,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      toggled: value,
      label: label,
      child: Hoverable(
        onTap: () => onChanged(!value),
        builder: (context, hover, _) => AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          width: 38,
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            color: value
                ? (hover
                      ? Color.lerp(AppColors.primary, Colors.white, 0.16)!
                      : AppColors.primary)
                : (hover
                      ? Color.lerp(AppColors2.switchOff, Colors.white, 0.10)!
                      : AppColors2.switchOff),
            boxShadow: [
              BoxShadow(
                color: AppColors.primary.withValues(alpha: value ? 0.35 : 0),
                blurRadius: 10,
              ),
            ],
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutBack,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: value ? AppColors.onPrimary : AppColors.disabledPin,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 30 px tall bordered button used in settings rows.
class SmallButton extends StatelessWidget {
  const SmallButton({
    super.key,
    required this.label,
    required this.onTap,
    this.trailing,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Hoverable(
      onTap: busy ? null : onTap,
      builder: (context, hover, press) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 30,
        padding: EdgeInsets.only(
          left: trailing == null ? 12 : 10,
          right: trailing == null ? 12 : 8,
        ),
        decoration: BoxDecoration(
          color: press
              ? Colors.white.withValues(alpha: 0.12)
              : hover
              ? Colors.white.withValues(alpha: 0.09)
              : AppColors2.fieldBg,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: hover ? AppColors.outlineStrong : AppColors.outline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) ...[
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: onTap == null && !busy
                      ? AppColors.sectionLabel
                      : AppColors.onSurface,
                ),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 6), trailing!],
          ],
        ),
      ),
    );
  }
}

/// 34 px bordered button with icon (details panel actions).
class IconLabelButton extends StatelessWidget {
  const IconLabelButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
    this.outlined = true,
  });

  final AppIcons icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? AppColors.onSurface;
    return Hoverable(
      onTap: onTap,
      builder: (context, hover, press) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: press
              ? Colors.white.withValues(alpha: 0.12)
              : hover
              ? Colors.white.withValues(alpha: outlined ? 0.08 : 0.05)
              : (outlined ? AppColors2.buttonBg : Colors.transparent),
          borderRadius: BorderRadius.circular(AppRadii.nav),
          border: outlined ? Border.all(color: AppColors.outline) : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppIcon(icon, size: 14, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 30 px text field (settings). Commits on submit or focus loss.
class AppTextField extends StatefulWidget {
  const AppTextField({
    super.key,
    required this.value,
    required this.onCommit,
    this.width = 190,
    this.mono = true,
    this.validator,
    this.numeric = false,
  });

  final String value;
  final ValueChanged<String> onCommit;
  final double width;
  final bool mono;
  final bool numeric;

  /// Returns true when the text is acceptable.
  final bool Function(String)? validator;

  @override
  State<AppTextField> createState() => _AppTextFieldState();
}

class _AppTextFieldState extends State<AppTextField> {
  late final _ctrl = TextEditingController(text: widget.value);
  final _focus = FocusNode();
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
      setState(() {});
    });
  }

  @override
  void didUpdateWidget(AppTextField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && widget.value != _ctrl.text) {
      _ctrl.text = widget.value;
    }
  }

  void _commit() {
    final t = _ctrl.text.trim();
    final ok = widget.validator?.call(t) ?? true;
    setState(() => _invalid = !ok);
    if (ok && t != widget.value) widget.onCommit(t);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final border = _invalid
        ? AppColors2.error
        : _focus.hasFocus
        ? AppColors.primary.withValues(alpha: 0.6)
        : AppColors.outline;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: widget.width,
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: AppColors2.fieldBg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: border),
      ),
      child: TextField(
        controller: _ctrl,
        focusNode: _focus,
        onSubmitted: (_) => _commit(),
        onChanged: (_) {
          if (_invalid) setState(() => _invalid = false);
        },
        keyboardType: widget.numeric
            ? TextInputType.number
            : TextInputType.text,
        inputFormatters: widget.numeric
            ? [FilteringTextInputFormatter.digitsOnly]
            : null,
        style: (widget.mono ? kMono : const TextStyle()).copyWith(
          fontSize: 12,
          color: AppColors.onSurface,
        ),
        cursorColor: AppColors.primary,
        cursorHeight: 14,
        decoration: const InputDecoration.collapsed(hintText: null),
      ),
    );
  }
}

class AppMenuItem {
  const AppMenuItem({
    required this.label,
    this.icon,
    this.onTap,
    this.destructive = false,
    this.checked = false,
  });

  final String label;
  final AppIcons? icon;
  final VoidCallback? onTap;
  final bool destructive;
  final bool checked;
}

/// Wraps a trigger and shows a styled popup menu anchored to it.
class AppMenu extends StatefulWidget {
  const AppMenu({
    super.key,
    required this.items,
    required this.builder,
    this.alignRight = false,
    this.minWidth = 180,
  });

  final List<AppMenuItem> items;
  final Widget Function(BuildContext context, bool open, VoidCallback toggle)
  builder;
  final bool alignRight;
  final double minWidth;

  @override
  State<AppMenu> createState() => _AppMenuState();
}

class _AppMenuState extends State<AppMenu> {
  final _link = LayerLink();
  final _ctrl = OverlayPortalController();
  bool _up = false;

  void _toggle() {
    if (_ctrl.isShowing) {
      _ctrl.hide();
    } else {
      final box = context.findRenderObject() as RenderBox?;
      if (box != null) {
        final bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
        final screen = MediaQuery.sizeOf(context).height;
        _up = screen - bottom < widget.items.length * 32 + 24;
      }
      _ctrl.show();
    }
    setState(() {});
  }

  void _close() {
    _ctrl.hide();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.alignRight ? 1.0 : -1.0;
    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _ctrl,
        overlayChildBuilder: (context) => CallbackShortcuts(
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
                  link: _link,
                  targetAnchor: Alignment(h, _up ? -1 : 1),
                  followerAnchor: Alignment(h, _up ? 1 : -1),
                  offset: Offset(0, _up ? -4 : 4),
                  child: Align(
                    alignment: Alignment(h, _up ? 1 : -1),
                    child: _MenuPanel(
                      items: widget.items,
                      minWidth: widget.minWidth,
                      onPicked: _close,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        child: widget.builder(context, _ctrl.isShowing, _toggle),
      ),
    );
  }
}

class _MenuPanel extends StatelessWidget {
  const _MenuPanel({
    required this.items,
    required this.minWidth,
    required this.onPicked,
  });
  final List<AppMenuItem> items;
  final double minWidth;
  final VoidCallback onPicked;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.scale(scale: 0.97 + 0.03 * t, child: child),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: minWidth),
        child: IntrinsicWidth(
          child: Glass(
            color: AppColors.surfaceCardStrong,
            borderColor: AppColors.outlineStrong,
            radius: 10,
            padding: const EdgeInsets.all(5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final item in items)
                  Hoverable(
                    onTap: item.onTap == null
                        ? null
                        : () {
                            onPicked();
                            item.onTap!();
                          },
                    builder: (context, hover, _) {
                      final color = item.onTap == null
                          ? AppColors.sectionLabel
                          : item.destructive
                          ? AppColors2.error
                          : AppColors.onSurface;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 90),
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: hover
                              ? (item.destructive
                                    ? AppColors2.error.withValues(alpha: 0.12)
                                    : AppColors.primary.withValues(alpha: 0.14))
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          children: [
                            if (item.icon != null) ...[
                              AppIcon(item.icon!, size: 15, color: color),
                              const SizedBox(width: 10),
                            ],
                            Expanded(
                              child: Text(
                                item.label,
                                maxLines: 1,
                                style: TextStyle(fontSize: 13, color: color),
                              ),
                            ),
                            if (item.checked) ...[
                              const SizedBox(width: 12),
                              AppIcon(
                                AppIcons.check,
                                size: 14,
                                color: AppColors.primary,
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Pop-up button showing the current value and a chevron.
class PopupSelect<T> extends StatelessWidget {
  const PopupSelect({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onChanged,
  });

  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return AppMenu(
      alignRight: true,
      minWidth: 160,
      items: [
        for (final v in values)
          AppMenuItem(
            label: label(v),
            checked: v == selected,
            onTap: () => onChanged(v),
          ),
      ],
      builder: (context, open, toggle) => SmallButton(
        label: label(selected),
        onTap: toggle,
        trailing: AnimatedRotation(
          turns: open ? 0.5 : 0,
          duration: const Duration(milliseconds: 160),
          child: AppIcon(
            AppIcons.chevronDown,
            size: 14,
            color: AppColors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Small glowing status dot.
class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.on, this.size = 8});
  final bool on;
  final double size;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: on ? AppColors.primary : AppColors.disabledDot,
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: on ? 1 : 0),
            blurRadius: size,
          ),
        ],
      ),
    );
  }
}
