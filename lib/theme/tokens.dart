import 'package:material_ui/material_ui.dart';

/// Color tokens from xray-design-reference/DESIGN.md.
abstract final class AppColors {
  static const background = Color(0xFF0B1112);
  static const surface = Color(0xFF161D1E);
  static const surfaceGlass = Color(0xB8131A1B); // rgba(19,26,27,.72)
  static const surfaceCard = Color(0xE0161D1E); // rgba(22,29,30,.88)
  static const surfaceCardStrong = Color(0xEB161D1E); // rgba(22,29,30,.92)
  static const sidebar = Color(0xFF121819);
  static const sidebarBorder = Color(0xFF222A2B);
  static const outline = Color(0xFF2A3334);
  static const outlineStrong = Color(0xFF3F484B);
  static const onSurface = Color(0xFFDEE3E5);
  static const onSurfaceVariant = Color(0xFFBFC8CB);
  static const label = Color(0xFFA9B3B6);
  static const sectionLabel = Color(0xFF899295);
  static const primary = Color(0xFF84D2E6);
  static const onPrimary = Color(0xFF003641);
  static const primaryContainer = Color(0xFF004E5D);
  static const onPrimaryContainer = Color(0xFFACEDFF);
  static const disconnectBg = Color(0xFF0F2A30);
  static const mapDotConnected = Color(0xFF3C6A74);
  static const mapDotDisconnected = Color(0xFF263335);
  static const disabledDot = Color(0xFF5B6669);
  static const disabledPin = Color(0xFF899295);
  static const otherServerPin = Color(0xFF5B7076);
  static const toolbarButton = Color(0x0FFFFFFF); // white 6%
}

abstract final class AppRadii {
  static const card = 16.0;
  static const avatar = 10.0;
  static const chip = 6.0;
  static const nav = 8.0;
}

const kTabular = [FontFeature.tabularFigures()];

ThemeData buildTheme() {
  final base = ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    colorScheme: const ColorScheme.dark(
      surface: AppColors.background,
      onSurface: AppColors.onSurface,
      onSurfaceVariant: AppColors.onSurfaceVariant,
      primary: AppColors.primary,
      onPrimary: AppColors.onPrimary,
      primaryContainer: AppColors.primaryContainer,
      onPrimaryContainer: AppColors.onPrimaryContainer,
      outline: AppColors.outline,
      outlineVariant: AppColors.outlineStrong,
    ),
    scaffoldBackgroundColor: AppColors.background,
    splashFactory: NoSplash.splashFactory,
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      decoration: BoxDecoration(
        color: const Color(0xFF1E2627),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.outline),
      ),
      textStyle: const TextStyle(fontSize: 12, color: AppColors.onSurface),
    ),
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: AppColors.onSurface,
      displayColor: AppColors.onSurface,
    ),
  );
}

/// Colours introduced by the Servers / Logs / Settings mockups.
abstract final class AppColors2 {
  static const toolbarBorder = Color(0xFF1C2324);
  static const tableBg = Color(0xFF0F1617);
  static const rowDivider = Color(0xFF182021);
  static const avatarSmall = Color(0xFF1F3A40);
  static const segmentSelected = Color(0xFF334A50);
  static const onSegmentSelected = Color(0xFFCDE7EE);
  static const consoleBg = Color(0xFF080D0E);
  static const logTime = Color(0xFF6F797B);
  static const logModule = Color(0xFF84A9B2);
  static const warning = Color(0xFFE8C26E);
  static const error = Color(0xFFFFB4AB);
  static const switchOff = Color(0xFF303637);
  static const fieldBg = Color(0x0DFFFFFF); // white 5%
  static const buttonBg = Color(0x0AFFFFFF); // white 4%
}

/// Ping colour: good < 60 ms, medium otherwise, timeout/error in red.
Color pingColor(int? ms) => ms == null
    ? AppColors2.error
    : ms < 60
    ? AppColors.primary
    : AppColors2.warning;

/// Monospace text for addresses, keys, ports and logs.
const kMono = TextStyle(
  fontFamily: 'SF Mono',
  fontFamilyFallback: ['Menlo', 'Monaco', 'Courier New'],
);
