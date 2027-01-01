import 'package:material_ui/material_ui.dart';

/// Complete dark palette for Rentgen — either the default cyan glass theme
/// or an Android 12+ Material You dynamic color derivation.
class AppPalette {
  const AppPalette({
    required this.background,
    required this.surface,
    required this.surfaceGlass,
    required this.surfaceCard,
    required this.surfaceCardStrong,
    required this.sidebar,
    required this.sidebarBorder,
    required this.outline,
    required this.outlineStrong,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.label,
    required this.sectionLabel,
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.disconnectBg,
    required this.mapDotConnected,
    required this.mapDotDisconnected,
    required this.disabledDot,
    required this.disabledPin,
    required this.otherServerPin,
    required this.toolbarBorder,
    required this.tableBg,
    required this.rowDivider,
    required this.avatarSmall,
    required this.segmentSelected,
    required this.onSegmentSelected,
    required this.consoleBg,
    required this.logTime,
    required this.logModule,
    required this.switchOff,
    required this.tooltipBg,
  });

  final Color background;
  final Color surface;
  final Color surfaceGlass;
  final Color surfaceCard;
  final Color surfaceCardStrong;
  final Color sidebar;
  final Color sidebarBorder;
  final Color outline;
  final Color outlineStrong;
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color label;
  final Color sectionLabel;
  final Color primary;
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color disconnectBg;
  final Color mapDotConnected;
  final Color mapDotDisconnected;
  final Color disabledDot;
  final Color disabledPin;
  final Color otherServerPin;
  final Color toolbarBorder;
  final Color tableBg;
  final Color rowDivider;
  final Color avatarSmall;
  final Color segmentSelected;
  final Color onSegmentSelected;
  final Color consoleBg;
  final Color logTime;
  final Color logModule;
  final Color switchOff;
  final Color tooltipBg;

  /// Signature Rentgen dark cyan palette (default).
  static const defaultDark = AppPalette(
    background: Color(0xFF0B1112),
    surface: Color(0xFF161D1E),
    surfaceGlass: Color(0xB8131A1B),
    surfaceCard: Color(0xE0161D1E),
    surfaceCardStrong: Color(0xEB161D1E),
    sidebar: Color(0xFF121819),
    sidebarBorder: Color(0xFF222A2B),
    outline: Color(0xFF2A3334),
    outlineStrong: Color(0xFF3F484B),
    onSurface: Color(0xFFDEE3E5),
    onSurfaceVariant: Color(0xFFBFC8CB),
    label: Color(0xFFA9B3B6),
    sectionLabel: Color(0xFF899295),
    primary: Color(0xFF84D2E6),
    onPrimary: Color(0xFF003641),
    primaryContainer: Color(0xFF004E5D),
    onPrimaryContainer: Color(0xFFACEDFF),
    disconnectBg: Color(0xFF0F2A30),
    mapDotConnected: Color(0xFF3C6A74),
    mapDotDisconnected: Color(0xFF263335),
    disabledDot: Color(0xFF5B6669),
    disabledPin: Color(0xFF899295),
    otherServerPin: Color(0xFF5B7076),
    toolbarBorder: Color(0xFF1C2324),
    tableBg: Color(0xFF0F1617),
    rowDivider: Color(0xFF182021),
    avatarSmall: Color(0xFF1F3A40),
    segmentSelected: Color(0xFF334A50),
    onSegmentSelected: Color(0xFFCDE7EE),
    consoleBg: Color(0xFF080D0E),
    logTime: Color(0xFF6F797B),
    logModule: Color(0xFF84A9B2),
    switchOff: Color(0xFF303637),
    tooltipBg: Color(0xFF1E2627),
  );

  /// Derives a cohesive dark glass palette from Android 12+ Material You Monet
  /// system colors (`android.R.color.system_accent1_*` / `neutral*`).
  static AppPalette fromAndroidDynamic(Map<String, int> raw) {
    Color pick(String key, Color fallback) {
      final v = raw[key];
      return v == null ? fallback : Color(v | 0xFF000000);
    }

    Color mix(Color a, Color b, double t) => Color.lerp(a, b, t) ?? a;

    final primary = pick('accent1_200', defaultDark.primary);
    final onPrimary = pick('accent1_800', defaultDark.onPrimary);
    final primaryContainer = pick('accent1_700', defaultDark.primaryContainer);
    final onPrimaryContainer = pick(
      'accent1_100',
      defaultDark.onPrimaryContainer,
    );
    final accent2Container = pick('accent2_700', defaultDark.segmentSelected);
    final onAccent2Container = pick(
      'accent2_100',
      defaultDark.onSegmentSelected,
    );

    final n900 = pick('neutral1_900', const Color(0xFF1A1C1E));
    final n800 = pick('neutral1_800', const Color(0xFF2F3133));
    final n100 = pick('neutral1_100', defaultDark.onSurface);
    final nv200 = pick('neutral2_200', defaultDark.onSurfaceVariant);
    final nv300 = pick('neutral2_300', defaultDark.label);
    final nv400 = pick('neutral2_400', defaultDark.sectionLabel);
    final nv600 = pick('neutral2_600', defaultDark.outlineStrong);
    final nv700 = pick('neutral2_700', defaultDark.outline);
    final nv800 = pick('neutral2_800', defaultDark.sidebarBorder);

    final background = mix(n900, const Color(0xFF060708), 0.45);
    final surface = mix(n900, n800, 0.14);
    final sidebar = mix(background, surface, 0.55);
    final tableBg = mix(background, surface, 0.35);
    final consoleBg = mix(background, const Color(0xFF000000), 0.32);

    return AppPalette(
      background: background,
      surface: surface,
      surfaceGlass: mix(background, surface, 0.65).withValues(alpha: 0.72),
      surfaceCard: surface.withValues(alpha: 0.88),
      surfaceCardStrong: surface.withValues(alpha: 0.92),
      sidebar: sidebar,
      sidebarBorder: mix(nv800, background, 0.25),
      outline: mix(nv700, background, 0.35),
      outlineStrong: mix(nv600, background, 0.25),
      onSurface: n100,
      onSurfaceVariant: nv200,
      label: nv300,
      sectionLabel: nv400,
      primary: primary,
      onPrimary: onPrimary,
      primaryContainer: primaryContainer,
      onPrimaryContainer: onPrimaryContainer,
      disconnectBg: mix(background, primaryContainer, 0.35),
      mapDotConnected: mix(background, primary, 0.42),
      mapDotDisconnected: mix(background, nv600, 0.28),
      disabledDot: mix(nv400, background, 0.30),
      disabledPin: nv400,
      otherServerPin: mix(nv400, primary, 0.25),
      toolbarBorder: mix(nv800, background, 0.45),
      tableBg: tableBg,
      rowDivider: mix(nv800, background, 0.50),
      avatarSmall: mix(background, primaryContainer, 0.55),
      segmentSelected: mix(background, accent2Container, 0.72),
      onSegmentSelected: onAccent2Container,
      consoleBg: consoleBg,
      logTime: mix(nv400, background, 0.18),
      logModule: mix(nv300, primary, 0.40),
      switchOff: mix(nv700, background, 0.25),
      tooltipBg: mix(surface, n800, 0.40),
    );
  }
}

/// Color tokens from xray-design-reference/DESIGN.md, dynamically switching
/// when Material You dynamic color is enabled on Android 12+.
abstract final class AppColors {
  static AppPalette _active = AppPalette.defaultDark;
  static AppPalette? _dynamicPalette;

  static AppPalette get active => _active;
  static bool get hasDynamicPalette => _dynamicPalette != null;
  static bool get isUsingDynamic =>
      _dynamicPalette != null && identical(_active, _dynamicPalette);

  /// Stores the Android 12+ Material You palette fetched from the OS.
  static void setDynamicPalette(Map<String, int>? raw, {bool enable = false}) {
    _dynamicPalette =
        (raw == null || raw.isEmpty) ? null : AppPalette.fromAndroidDynamic(raw);
    applyDynamic(enable);
  }

  /// Switches between the Android dynamic palette and the default cyan theme.
  static void applyDynamic(bool enabled) {
    _active = (enabled && _dynamicPalette != null)
        ? _dynamicPalette!
        : AppPalette.defaultDark;
  }

  static Color get background => _active.background;
  static Color get surface => _active.surface;
  static Color get surfaceGlass => _active.surfaceGlass;
  static Color get surfaceCard => _active.surfaceCard;
  static Color get surfaceCardStrong => _active.surfaceCardStrong;
  static Color get sidebar => _active.sidebar;
  static Color get sidebarBorder => _active.sidebarBorder;
  static Color get outline => _active.outline;
  static Color get outlineStrong => _active.outlineStrong;
  static Color get onSurface => _active.onSurface;
  static Color get onSurfaceVariant => _active.onSurfaceVariant;
  static Color get label => _active.label;
  static Color get sectionLabel => _active.sectionLabel;
  static Color get primary => _active.primary;
  static Color get onPrimary => _active.onPrimary;
  static Color get primaryContainer => _active.primaryContainer;
  static Color get onPrimaryContainer => _active.onPrimaryContainer;
  static Color get disconnectBg => _active.disconnectBg;
  static Color get mapDotConnected => _active.mapDotConnected;
  static Color get mapDotDisconnected => _active.mapDotDisconnected;
  static Color get disabledDot => _active.disabledDot;
  static Color get disabledPin => _active.disabledPin;
  static Color get otherServerPin => _active.otherServerPin;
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
    colorScheme: ColorScheme.dark(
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
        color: AppColors.active.tooltipBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.outline),
      ),
      textStyle: TextStyle(fontSize: 12, color: AppColors.onSurface),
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
  static Color get toolbarBorder => AppColors.active.toolbarBorder;
  static Color get tableBg => AppColors.active.tableBg;
  static Color get rowDivider => AppColors.active.rowDivider;
  static Color get avatarSmall => AppColors.active.avatarSmall;
  static Color get segmentSelected => AppColors.active.segmentSelected;
  static Color get onSegmentSelected => AppColors.active.onSegmentSelected;
  static Color get consoleBg => AppColors.active.consoleBg;
  static Color get logTime => AppColors.active.logTime;
  static Color get logModule => AppColors.active.logModule;
  static const success = Color(0xFF5CD6A5);
  static const warning = Color(0xFFE8C26E);
  static const error = Color(0xFFFFB4AB);
  static Color get switchOff => AppColors.active.switchOff;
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
