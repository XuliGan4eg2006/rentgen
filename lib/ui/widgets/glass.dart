import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../theme/tokens.dart';

/// Frosted card used over the map.
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    required this.child,
    this.color,
    this.borderColor,
    this.radius = AppRadii.card,
    this.padding = EdgeInsets.zero,
    this.blur = 12,
  });

  final Widget child;
  final Color? color;
  final Color? borderColor;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double blur;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: r,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: padding,
          decoration: BoxDecoration(
            color: color ?? AppColors.surfaceGlass,
            borderRadius: r,
            border: Border.all(color: borderColor ?? AppColors.outline),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Tracks hover / press for custom-styled buttons.
class Hoverable extends StatefulWidget {
  const Hoverable({
    super.key,
    required this.builder,
    this.onTap,
    this.cursor = SystemMouseCursors.click,
  });

  final Widget Function(BuildContext context, bool hovered, bool pressed)
  builder;
  final VoidCallback? onTap;
  final MouseCursor cursor;

  @override
  State<Hoverable> createState() => _HoverableState();
}

class _HoverableState extends State<Hoverable> {
  bool _hover = false;
  bool _press = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? widget.cursor : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _press = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _press = true) : null,
        onTapCancel: enabled ? () => setState(() => _press = false) : null,
        onTapUp: enabled ? (_) => setState(() => _press = false) : null,
        onTap: widget.onTap,
        child: widget.builder(context, _hover && enabled, _press),
      ),
    );
  }
}
