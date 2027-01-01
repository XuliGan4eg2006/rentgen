import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Stroke icons taken verbatim from the design reference (24×24 viewBox).
enum AppIcons {
  home('<path d="M4 11l8-7 8 7v9h-5v-6H9v6H4z"/>'),
  servers(
    '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18a14 14 0 0 1 0-18"/>',
  ),
  logs('<path d="M6 3h9l4 4v14H6z"/><path d="M14 3v5h5M9 13h7M9 17h5"/>'),
  settings(
    '<path d="M4 7h10M18 7h2M4 17h4M12 17h8"/><circle cx="16" cy="7" r="2"/><circle cx="10" cy="17" r="2"/>',
  ),
  bolt('<path d="M13 3L5 14h6l-1 7 8-11h-6z"/>'),
  refresh(
    '<path d="M20 11a8 8 0 0 0-14.5-4.5M4 4v4h4"/><path d="M4 13a8 8 0 0 0 14.5 4.5M20 20v-4h-4"/>',
  ),
  plus('<path d="M12 5v14M5 12h14"/>'),
  clock('<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>'),
  globe(
    '<circle cx="12" cy="12" r="8.5"/><path d="M3.5 12h17M12 3.5a13 13 0 0 1 0 17a13 13 0 0 1 0-17"/>',
  ),
  arrowDown('<path d="M12 5v14M6 13l6 6 6-6"/>'),
  arrowUp('<path d="M12 19V5M6 11l6-6 6 6"/>'),
  chevronDown('<path d="M6 9l6 6 6-6"/>'),
  check('<path d="M5 12.5l4.5 4.5L19 7.5"/>'),
  power('<path d="M12 3v9"/><path d="M6.3 6.3a8 8 0 1 0 11.4 0"/>'),
  search('<circle cx="11" cy="11" r="7"/><path d="M20 20l-4-4"/>'),
  star(
    '<path d="M12 3.5l2.6 5.3 5.8.8-4.2 4.1 1 5.8-5.2-2.7-5.2 2.7 1-5.8-4.2-4.1 5.8-.8z"/>',
  ),
  more(
    '<circle cx="5" cy="12" r="1.2"/><circle cx="12" cy="12" r="1.2"/><circle cx="19" cy="12" r="1.2"/>',
  ),
  stop('<rect x="6" y="6" width="12" height="12" rx="1"/>'),
  pause('<path d="M8 5v14M16 5v14"/>'),
  play('<path d="M7 4.5v15l12-7.5z"/>'),
  copy(
    '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/>',
  ),
  folder(
    '<path d="M3 6a1 1 0 0 1 1-1h5l2 2h9a1 1 0 0 1 1 1v10a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1z"/>',
  ),
  trash('<path d="M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3"/>'),
  edit('<path d="M4 20h4L19 9l-4-4L4 16z"/><path d="M14 6l4 4"/>'),
  qr(
    '<path d="M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4z"/><path d="M14 14h2v2h-2zM18 14h2M14 18h2v2M18 18h2v2h-2"/>',
  ),
  link(
    '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
  ),
  activity('<path d="M3 12h4l2.5-7 5 14 2.5-7H21"/>'),
  close('<path d="M6 6l12 12M18 6L6 18"/>');

  const AppIcons(this.body);
  final String body;
}

class AppIcon extends StatelessWidget {
  const AppIcon(
    this.icon, {
    super.key,
    this.size = 18,
    this.color,
    this.strokeWidth = 2,
    this.filled = false,
  });

  final AppIcons icon;
  final double size;
  final Color? color;
  final double strokeWidth;

  /// Fills closed shapes with the icon colour (e.g. a favourite star).
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final c =
        color ??
        DefaultTextStyle.of(context).style.color ??
        const Color(0xFFDEE3E5);
    return SvgPicture.string(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="${filled ? '#000' : 'none'}" '
      'stroke="#000" stroke-width="$strokeWidth" stroke-linecap="round" '
      'stroke-linejoin="round">${icon.body}</svg>',
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(c, BlendMode.srcIn),
    );
  }
}

/// Rentgen's vector brand mark (transparent R + X-ray beam).
class RentgenLogo extends StatelessWidget {
  const RentgenLogo({super.key, this.size = 18});
  final double size;

  static const _svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="ur" x1="215" y1="230" x2="780" y2="620" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#6DDDE9"/>
      <stop offset="100%" stop-color="#60CEDC"/>
    </linearGradient>
    <linearGradient id="lr" x1="215" y1="510" x2="845" y2="810" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#76E9F2"/>
      <stop offset="100%" stop-color="#83F3F8"/>
    </linearGradient>
    <linearGradient id="bm" x1="454" y1="504" x2="1024" y2="180" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#B6FAFE"/>
      <stop offset="78%" stop-color="#77E0EC"/>
      <stop offset="100%" stop-color="#5EB2B8" stop-opacity="0"/>
    </linearGradient>
  </defs>
  <path d="M 237,230 L 574,230 A 208,208 0 0 1 574,646 L 510,507 L 574,507 A 69,69 0 0 0 574,369 L 237,369 A 22,22 0 0 1 215,347 L 215,252 A 22,22 0 0 1 237,230 Z" fill="url(#ur)"/>
  <path d="M 237,507 L 395,507 A 59,59 0 0 0 513,507 L 572,507 Q 583,507 592,516 L 840,782 Q 855,798 846,806 Q 840,811 825,811 L 684,811 Q 664,811 650,796 L 510,653 Q 498,642 482,642 L 385,642 L 385,789 A 22,22 0 0 1 363,811 L 237,811 A 22,22 0 0 1 215,789 L 215,529 A 22,22 0 0 1 237,507 Z" fill="url(#lr)"/>
  <path d="M 441,499 C 497,354 727,144 1024,178 L 1024,188 C 731,158 511,374 467,509 Z" fill="url(#bm)"/>
  <circle cx="454" cy="504" r="42" fill="#B5F9FC"/>
</svg>
''';

  @override
  Widget build(BuildContext context) {
    return SvgPicture.string(_svg, width: size, height: size);
  }
}
