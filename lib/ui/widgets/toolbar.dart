import 'package:material_ui/material_ui.dart';

import '../../theme/tokens.dart';
import '../shell/window_chrome.dart';
import 'app_icon.dart';
import 'glass.dart';

/// 52 px page header: title on the left, optional search and actions.
class PageToolbar extends StatelessWidget {
  const PageToolbar({
    super.key,
    required this.title,
    this.search,
    this.actions = const [],
    this.bordered = true,
  });

  final String title;
  final Widget? search;
  final List<Widget> actions;
  final bool bordered;

  @override
  Widget build(BuildContext context) {
    return WindowDragArea(
      child: Container(
        height: 52,
        padding: const EdgeInsets.fromLTRB(20, 0, 16, 0),
        decoration: bordered
            ? const BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: AppColors2.toolbarBorder),
                ),
              )
            : null,
        child: Row(
          children: [
            Expanded(
              child: IgnorePointer(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            ?search,
            for (final a in actions) ...[const SizedBox(width: 8), a],
          ],
        ),
      ),
    );
  }
}

class SearchField extends StatefulWidget {
  const SearchField({
    super.key,
    required this.hint,
    required this.onChanged,
    this.width = 220,
  });

  final String hint;
  final ValueChanged<String> onChanged;
  final double width;

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Flexible(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.width, minWidth: 80),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: AppColors.toolbarButton,
            borderRadius: BorderRadius.circular(AppRadii.nav),
            border: Border.all(
              color: _focus.hasFocus
                  ? AppColors.primary.withValues(alpha: 0.6)
                  : AppColors.outline,
            ),
          ),
          child: Row(
            children: [
              const AppIcon(AppIcons.search, size: 16, color: AppColors.label),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  onChanged: (v) {
                    setState(() {});
                    widget.onChanged(v);
                  },
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.onSurface,
                  ),
                  cursorColor: AppColors.primary,
                  cursorHeight: 15,
                  decoration: InputDecoration.collapsed(
                    hintText: widget.hint,
                    hintStyle: const TextStyle(
                      fontSize: 13,
                      color: AppColors.sectionLabel,
                    ),
                  ),
                ),
              ),
              if (_ctrl.text.isNotEmpty)
                Hoverable(
                  onTap: () {
                    _ctrl.clear();
                    setState(() {});
                    widget.onChanged('');
                  },
                  builder: (context, hover, _) => AppIcon(
                    AppIcons.close,
                    size: 14,
                    color: hover ? AppColors.onSurface : AppColors.label,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

enum BusyEffect { spin, pulse }

/// 34×34 icon button used in toolbars.
class ToolbarButton extends StatefulWidget {
  const ToolbarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.busy = false,
    this.busyEffect = BusyEffect.spin,
    this.active = false,
  });

  final AppIcons icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool busy;
  final BusyEffect busyEffect;

  /// Highlights the button as a toggled-on state.
  final bool active;

  @override
  State<ToolbarButton> createState() => _ToolbarButtonState();
}

class _ToolbarButtonState extends State<ToolbarButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void didUpdateWidget(ToolbarButton old) {
    super.didUpdateWidget(old);
    if (widget.busy && !_c.isAnimating) {
      widget.busyEffect == BusyEffect.spin
          ? _c.repeat()
          : _c.repeat(reverse: true);
    } else if (!widget.busy && _c.isAnimating) {
      _c
          .animateTo(
            widget.busyEffect == BusyEffect.spin ? 1 : 0,
            duration: const Duration(milliseconds: 250),
          )
          .then((_) {
            if (widget.busyEffect == BusyEffect.spin && mounted) _c.value = 0;
          });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final highlight = widget.busy || widget.active;
    return Tooltip(
      message: widget.tooltip,
      child: Hoverable(
        onTap: widget.busy ? null : widget.onTap,
        builder: (context, hover, press) => AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.nav),
            color: widget.active
                ? AppColors.primary.withValues(alpha: 0.16)
                : press
                ? Colors.white.withValues(alpha: 0.14)
                : hover
                ? Colors.white.withValues(alpha: 0.10)
                : AppColors.toolbarButton,
          ),
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, child) => widget.busyEffect == BusyEffect.spin
                ? Transform.rotate(angle: _c.value * 6.283185, child: child)
                : Opacity(opacity: 1 - _c.value * 0.6, child: child),
            child: AppIcon(
              widget.icon,
              color: highlight ? AppColors.primary : AppColors.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}
