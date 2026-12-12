/// The app's look: centred serif titles, pill buttons, and white rounded
/// fields and cards on a light grey page; the same shapes on dark grey in
/// dark mode.
///
/// The palette is this app's own. Typography, radii, spacing and most light
/// colours are Vizor's mobile design tokens
/// (`Vizor-Wallet/lib/src/core/theme/`: `primitives.dart`,
/// `app_typography.dart` `AppTypographyMobile`, `app_radii.dart`,
/// `app_spacing.dart`, `colors/*.dart`), and the theme is a port of
/// `features/splits/splits_theme.dart`. The light muted text and destructive
/// colours are darker than Vizor's; the dark window, ground, muted text,
/// destructive, subtle border and secondary colours are lighter. In both
/// modes every text colour has at least 4.5:1 contrast on window, ground and
/// its own fill (WCAG 2.x AA; lowest: light destructive on its fill, 4.56:1;
/// dark destructive on ground, 4.57:1). Fonts: Young Serif and Geist, both
/// SIL OFL 1.1 (`assets/fonts/*-OFL.txt`).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The colours one brightness draws with.
class _Tokens {
  const _Tokens({
    required this.window,
    required this.ground,
    required this.inverse,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.textInverse,
    required this.destructive,
    required this.destructiveSubtle,
    required this.borderSubtle,
    required this.borderRegular,
    required this.borderStrong,
    required this.primaryBg,
    required this.primaryLabel,
    required this.secondaryBg,
    required this.secondaryLabel,
    required this.disabledBg,
    required this.disabledLabel,
    required this.icon,
  });

  final Color window;
  final Color ground;
  final Color inverse;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color textInverse;
  final Color destructive;
  final Color destructiveSubtle;
  final Color borderSubtle;
  final Color borderRegular;
  final Color borderStrong;
  final Color primaryBg;
  final Color primaryLabel;
  final Color secondaryBg;
  final Color secondaryLabel;
  final Color disabledBg;
  final Color disabledLabel;
  final Color icon;
}

const _light = _Tokens(
  window: Color(0xFFF7F7F7),
  ground: Color(0xFFFFFFFF),
  inverse: Color(0xFF2E3232),
  textPrimary: Color(0xFF4D5252),
  textSecondary: Color(0xFF626767),
  textMuted: Color(0xFF707171),
  textInverse: Color(0xFFFFFFFF),
  destructive: Color(0xFFA63EB9),
  destructiveSubtle: Color(0xFFF6ECF9),
  borderSubtle: Color(0xFFE1E1E1),
  borderRegular: Color(0xFFD4D4D4),
  borderStrong: Color(0xFF141818),
  primaryBg: Color(0xFF2E3232),
  primaryLabel: Color(0xFFEBEBEB),
  secondaryBg: Color(0xFFFFFFFF),
  secondaryLabel: Color(0xFF141818),
  disabledBg: Color(0x33B8B8B8),
  disabledLabel: Color(0x80858686),
  icon: Color(0xFF4D5252),
);

const _dark = _Tokens(
  window: Color(0xFF1C1C1C),
  ground: Color(0xFF282C2C),
  inverse: Color(0xFFF7F7F7),
  textPrimary: Color(0xFFC2C3C3),
  textSecondary: Color(0xFFA3A4A4),
  textMuted: Color(0xFF929393),
  textInverse: Color(0xFF141818),
  destructive: Color(0xFFCD6CDE),
  destructiveSubtle: Color(0xFF2F133A),
  borderSubtle: Color(0xFF3A3F3F),
  borderRegular: Color(0xFF4D5252),
  borderStrong: Color(0xFFF7F7F7),
  primaryBg: Color(0xFFF7F7F7),
  primaryLabel: Color(0xFF1B1F1F),
  secondaryBg: Color(0xFF3A3F3F),
  secondaryLabel: Color(0xFFF7F7F7),
  disabledBg: Color(0x334D5252),
  disabledLabel: Color(0x80858686),
  icon: Color(0xFFC2C3C3),
);

const _serif = 'Young Serif';
const _sans = 'Geist';

const _headlineLarge = TextStyle(
  fontFamily: _serif,
  fontWeight: FontWeight.w400,
  fontSize: 28,
  height: 30 / 28,
  letterSpacing: -0.28,
);
const _headlineSmall = TextStyle(
  fontFamily: _sans,
  fontWeight: FontWeight.w500,
  fontSize: 18,
  height: 22 / 18,
);
const _bodyLarge = TextStyle(
  fontFamily: _sans,
  fontWeight: FontWeight.w500,
  fontSize: 18,
  height: 26 / 18,
  letterSpacing: -0.24,
);
const _bodyMedium = TextStyle(
  fontFamily: _sans,
  fontWeight: FontWeight.w400,
  fontSize: 16,
  height: 25 / 16,
  letterSpacing: -0.21,
);
const _bodySmall = TextStyle(
  fontFamily: _sans,
  fontWeight: FontWeight.w400,
  fontSize: 14,
  height: 20 / 14,
  letterSpacing: -0.12,
);
const _labelLarge = TextStyle(
  fontFamily: _sans,
  fontWeight: FontWeight.w500,
  fontSize: 16,
  height: 17 / 16,
  letterSpacing: -0.06,
);

/// Spacing scale (`app_spacing.dart`).
const double _sm = 16;
const double _md = 24;
const double _s = 12;
const double _xs = 8;
const double _xxs = 4;

/// Corner radii (`app_radii.dart`).
const double _radiusMedium = 16;
const double _radiusLarge = 24;

/// Button height on mobile (`app_sizing.dart` `AppButtonSizingMobile`).
const double _buttonHeight = 50;

ThemeData splitzLight() => _theme(Brightness.light, _light);
ThemeData splitzDark() => _theme(Brightness.dark, _dark);

/// Registers the bundled fonts' licences with the licence page.
void registerFontLicences() {
  LicenseRegistry.addLicense(() async* {
    for (final (name, path) in const [
      ('Young Serif', 'assets/fonts/YoungSerif-OFL.txt'),
      ('Geist', 'assets/fonts/Geist-OFL.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([name], await rootBundle.loadString(path));
    }
  });
}

ThemeData _theme(Brightness brightness, _Tokens c) {
  final base = ThemeData(brightness: brightness, useMaterial3: true);
  const pill = StadiumBorder();
  const pillPadding = EdgeInsets.symmetric(horizontal: _md, vertical: _s);
  const minSize = Size(64, _buttonHeight);
  final rounded = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(_radiusLarge),
  );
  final field = OutlineInputBorder(
    borderRadius: BorderRadius.circular(_radiusMedium),
    borderSide: BorderSide.none,
  );

  final text = base.textTheme
      .apply(
        fontFamily: _sans,
        bodyColor: c.textPrimary,
        displayColor: c.textPrimary,
      )
      .copyWith(
        titleLarge: _headlineSmall.copyWith(color: c.textPrimary),
        titleMedium: _labelLarge.copyWith(color: c.textPrimary),
        titleSmall: _labelLarge.copyWith(color: c.textSecondary),
        bodyLarge: _bodyLarge.copyWith(color: c.textPrimary),
        bodyMedium: _bodyMedium.copyWith(color: c.textPrimary),
        bodySmall: _bodySmall.copyWith(color: c.textSecondary),
        headlineMedium: _headlineLarge.copyWith(color: c.textPrimary),
      );

  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: c.window,
    canvasColor: c.window,
    colorScheme: base.colorScheme.copyWith(
      primary: c.primaryBg,
      onPrimary: c.primaryLabel,
      secondary: c.primaryBg,
      onSecondary: c.primaryLabel,
      surface: c.window,
      onSurface: c.textPrimary,
      onSurfaceVariant: c.textSecondary,
      surfaceContainerLowest: c.ground,
      surfaceContainerLow: c.ground,
      surfaceContainer: c.ground,
      surfaceContainerHigh: c.ground,
      surfaceContainerHighest: c.ground,
      outline: c.borderRegular,
      outlineVariant: c.borderSubtle,
      error: c.destructive,
      errorContainer: c.destructiveSubtle,
      onErrorContainer: c.textPrimary,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.window,
      foregroundColor: c.textPrimary,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      titleTextStyle: _headlineLarge.copyWith(color: c.textPrimary),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.primaryBg,
        foregroundColor: c.primaryLabel,
        disabledBackgroundColor: c.disabledBg,
        disabledForegroundColor: c.disabledLabel,
        shape: pill,
        padding: pillPadding,
        minimumSize: minSize,
        textStyle: _labelLarge,
        elevation: 0,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: c.secondaryBg,
        foregroundColor: c.secondaryLabel,
        disabledForegroundColor: c.disabledLabel,
        side: BorderSide.none,
        shape: pill,
        padding: pillPadding,
        minimumSize: minSize,
        textStyle: _labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c.textPrimary,
        shape: pill,
        textStyle: _labelLarge,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: c.icon),
    ),
    cardTheme: CardThemeData(
      color: c.ground,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: const EdgeInsets.symmetric(vertical: _xxs),
      shape: rounded,
    ),
    listTileTheme: ListTileThemeData(
      titleTextStyle: _labelLarge.copyWith(color: c.textPrimary),
      subtitleTextStyle: _bodyMedium.copyWith(color: c.textSecondary),
      leadingAndTrailingTextStyle: _bodyMedium.copyWith(color: c.textPrimary),
      iconColor: c.icon,
      contentPadding: const EdgeInsets.symmetric(horizontal: _sm),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.ground,
      border: field,
      enabledBorder: field,
      focusedBorder: field.copyWith(
        borderSide: BorderSide(color: c.borderStrong, width: 1.5),
      ),
      errorBorder: field.copyWith(borderSide: BorderSide(color: c.destructive)),
      focusedErrorBorder: field.copyWith(
        borderSide: BorderSide(color: c.destructive, width: 1.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: _sm, vertical: _sm),
      hintStyle: _bodyMedium.copyWith(color: c.textMuted),
      labelStyle: _bodyMedium.copyWith(color: c.textSecondary),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.ground,
      selectedColor: c.primaryBg,
      secondarySelectedColor: c.primaryBg,
      checkmarkColor: c.primaryLabel,
      labelStyle: _bodyMedium.copyWith(
        color: WidgetStateColor.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.primaryLabel : c.textPrimary,
        ),
      ),
      secondaryLabelStyle: _bodyMedium.copyWith(color: c.primaryLabel),
      side: BorderSide.none,
      shape: pill,
      padding: const EdgeInsets.symmetric(horizontal: _s, vertical: _xs),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: const CircleBorder(),
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.primaryBg : null,
      ),
      checkColor: WidgetStatePropertyAll(c.primaryLabel),
    ),
    dividerTheme: DividerThemeData(color: c.borderSubtle, space: 1),
    dialogTheme: DialogThemeData(
      backgroundColor: c.ground,
      surfaceTintColor: Colors.transparent,
      shape: rounded,
      titleTextStyle: _headlineSmall.copyWith(color: c.textPrimary),
      contentTextStyle: _bodyMedium.copyWith(color: c.textSecondary),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.window,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(_radiusLarge)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.ground,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_radiusMedium),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.inverse,
      contentTextStyle: _bodyMedium.copyWith(color: c.textInverse),
      shape: rounded,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: c.primaryBg),
  );
}
