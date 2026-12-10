import 'package:flutter/material.dart';

import 'platform.dart';

/// Design tokens from the spec: Spotify's dark layout, Apple Music's restraint.
abstract final class SonarColors {
  static const background = Color(0xFF0E0E0E);
  static const surface = Color(0xFF181818);
  static const surfaceElevated = Color(0xFF222222);
  static const textPrimary = Color(0xFFFFFFFF);
  static const textSecondary = Color(0xFFA7A7A7);
  static const divider = Color(0xFF2A2A2A);
  static const accentDefault = Color(0xFF1ED760);
}

/// Bundled in assets/fonts; weights 400–800 (pubspec.yaml). The TV app uses
/// Sonar as a package, and Flutter names a package's fonts after it.
abstract final class SonarFonts {
  static const family = isTv ? 'packages/sonar/Figtree' : 'Figtree';

  /// The lyrics fonts of the moving backgrounds (widgets/scene_lyrics.dart).
  static const fredoka = isTv ? 'packages/sonar/Fredoka' : 'Fredoka';
  static const quicksand = isTv ? 'packages/sonar/Quicksand' : 'Quicksand';
  static const dmSerif = isTv ? 'packages/sonar/DM Serif Display' : 'DM Serif Display';
}

abstract final class SonarRadius {
  static const art = 12.0;
  static const card = 16.0;
  static const miniPlayer = 14.0;
}

abstract final class SonarSpacing {
  static const gutter = 16.0;
  static const section = 24.0;
}

abstract final class SonarMotion {
  static const fast = Duration(milliseconds: 200);
  static const normal = Duration(milliseconds: 260);
  static const curve = Curves.easeOutCubic;
}

/// Focus that shows from the couch: the TV's remote moves a highlight, and
/// Material's own focus tint is too faint to follow at that distance. It is
/// the UI's own white (a green tint got lost over the coloured scenes): a
/// soft white lift on whatever has focus...
const tvFocusColor = Color(0x2EFFFFFF);

/// ...and a white ring round it.
const tvFocusRing = BorderSide(color: Color(0xFFFFFFFF), width: 3);

/// A pill that has focus (the Lyrics / Up next switch): white, dark text.
const tvFocusPill = Color(0xF2FFFFFF);

/// The ring, only while focused.
final tvRingWhenFocused = WidgetStateProperty.resolveWith<BorderSide?>(
  (s) => s.contains(WidgetState.focused) ? tvFocusRing : null,
);
WidgetStateProperty<Color?> _whenFocused(Color c) =>
    WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused) ? c : null);

ThemeData buildSonarTheme({bool? tv}) {
  tv ??= onTv;
  const scheme = ColorScheme.dark(
    primary: SonarColors.accentDefault,
    onPrimary: Colors.black,
    secondary: SonarColors.accentDefault,
    surface: SonarColors.background,
    onSurface: SonarColors.textPrimary,
    surfaceContainerHighest: SonarColors.surfaceElevated,
    outline: SonarColors.divider,
  );

  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    fontFamily: SonarFonts.family,
    scaffoldBackgroundColor: SonarColors.background,
    canvasColor: SonarColors.background,
    splashFactory: InkSparkle.splashFactory,
  );

  final text = base.textTheme.apply(bodyColor: SonarColors.textPrimary, displayColor: SonarColors.textPrimary);

  return base.copyWith(
    focusColor: tv ? tvFocusColor : null,
    iconButtonTheme: tv
        ? IconButtonThemeData(
            style: ButtonStyle(
              overlayColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.focused)
                    ? tvFocusColor
                    : states.contains(WidgetState.pressed)
                    ? const Color(0x1FFFFFFF)
                    : null,
              ),
              side: tvRingWhenFocused,
            ),
          )
        : null,
    textButtonTheme: tv
        ? TextButtonThemeData(
            style: ButtonStyle(overlayColor: _whenFocused(tvFocusColor), side: tvRingWhenFocused),
          )
        : null,
    outlinedButtonTheme: tv
        ? OutlinedButtonThemeData(
            style: ButtonStyle(overlayColor: _whenFocused(tvFocusColor), side: tvRingWhenFocused),
          )
        : null,
    // A theme's colours replace SegmentedButton's own outright, so these
    // repeat its usual ones (Material 3) around the focused pill.
    segmentedButtonTheme: tv
        ? SegmentedButtonThemeData(
            style: ButtonStyle(
              backgroundColor: WidgetStateProperty.resolveWith(
                (s) => s.contains(WidgetState.focused)
                    ? tvFocusPill
                    : s.contains(WidgetState.selected)
                    ? scheme.secondaryContainer
                    : const Color(0x00000000),
              ),
              foregroundColor: WidgetStateProperty.resolveWith(
                (s) => s.contains(WidgetState.focused)
                    ? SonarColors.background
                    : s.contains(WidgetState.disabled)
                    ? scheme.onSurface.withValues(alpha: 0.38)
                    : s.contains(WidgetState.selected)
                    ? scheme.onSecondaryContainer
                    : scheme.onSurface,
              ),
              overlayColor: _whenFocused(const Color(0x00000000)),
            ),
          )
        : null,
    textTheme: text.copyWith(
      headlineMedium: text.headlineMedium?.copyWith(fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.5),
      titleLarge: text.titleLarge?.copyWith(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.3),
      titleMedium: text.titleMedium?.copyWith(fontSize: 16, fontWeight: FontWeight.w600),
      bodyMedium: text.bodyMedium?.copyWith(fontSize: 14, color: SonarColors.textSecondary),
      bodySmall: text.bodySmall?.copyWith(fontSize: 13, color: SonarColors.textSecondary),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    dividerTheme: const DividerThemeData(color: Colors.transparent, space: 0),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: SonarColors.surfaceElevated,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(SonarRadius.art), borderSide: BorderSide.none),
      hintStyle: const TextStyle(color: SonarColors.textSecondary),
      labelStyle: const TextStyle(color: SonarColors.textSecondary),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: SonarColors.accentDefault,
        foregroundColor: Colors.black,
        minimumSize: const Size.fromHeight(52),
        shape: const StadiumBorder(),
        textStyle: text.labelLarge?.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
      ).copyWith(side: tv ? tvRingWhenFocused : null),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: SonarColors.surfaceElevated,
      showDragHandle: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(SonarRadius.card))),
    ),
    dialogTheme: const DialogThemeData(backgroundColor: SonarColors.surfaceElevated),
    popupMenuTheme: const PopupMenuThemeData(color: SonarColors.surfaceElevated),
    // Off, Material's own switch is a dark track on a dark page, easy to
    // miss: a grey thumb and outline show it's there and off.
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? null : SonarColors.textSecondary),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? null : SonarColors.textSecondary,
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: SonarColors.surfaceElevated,
      // Its lighter grey sets it apart; a shadow on near-black reads as a second frame.
      elevation: 0,
      // SnackBar uses this style as is (no merge with the theme), so name the family.
      contentTextStyle: TextStyle(fontFamily: SonarFonts.family, color: SonarColors.textPrimary),
    ),
    tabBarTheme: const TabBarThemeData(
      labelColor: SonarColors.textPrimary,
      unselectedLabelColor: SonarColors.textSecondary,
      indicatorColor: SonarColors.textPrimary,
      dividerColor: Colors.transparent,
      tabAlignment: TabAlignment.start,
      labelStyle: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
    ),
    navigationBarTheme: NavigationBarThemeData(
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => text.labelMedium?.copyWith(
          fontSize: 12,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? SonarColors.textPrimary : SonarColors.textSecondary,
        ),
      ),
    ),
    sliderTheme: const SliderThemeData(
      trackHeight: 4,
      activeTrackColor: SonarColors.textPrimary,
      inactiveTrackColor: Color(0x40FFFFFF),
      thumbColor: SonarColors.textPrimary,
      overlayShape: RoundSliderOverlayShape(overlayRadius: 14),
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {TargetPlatform.android: FadeForwardsPageTransitionsBuilder()},
    ),
  );
}
