import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const dashboardBackground = Color(0xfff4f4f5);
const dashboardOnline = Color(0xff16804a);

const dashboardSystemBars = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.dark,
  statusBarBrightness: Brightness.light,
  systemStatusBarContrastEnforced: false,
  systemNavigationBarColor: dashboardBackground,
  systemNavigationBarDividerColor: Colors.transparent,
  systemNavigationBarIconBrightness: Brightness.dark,
  systemNavigationBarContrastEnforced: false,
);

ThemeData sharkDuckTheme() {
  const colors = ColorScheme.light(
    primary: Color(0xff185aca),
    onPrimary: Color(0xffffffff),
    primaryContainer: Color(0xffe9f1ff),
    onPrimaryContainer: Color(0xff114fae),
    secondary: Color(0xff9c4907),
    onSecondary: Color(0xffffffff),
    secondaryContainer: Color(0xfffff1db),
    onSecondaryContainer: Color(0xff904008),
    surface: Color(0xffffffff),
    onSurface: Color(0xff18181b),
    onSurfaceVariant: Color(0xff52525b),
    surfaceContainerLow: Color(0xffffffff),
    surfaceContainer: Color(0xfff4f4f5),
    surfaceContainerHigh: Color(0xffe4e4e7),
    surfaceContainerHighest: Color(0xffffffff),
    outline: Color(0xff73737e),
    outlineVariant: Color(0xffd8d8de),
    error: Color(0xffbc2626),
    onError: Color(0xffffffff),
    surfaceTint: Colors.transparent,
  );
  final base = ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: dashboardBackground,
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  final buttons = ButtonStyle(
    animationDuration: Duration.zero,
    overlayColor: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.pressed)
          ? Colors.black.withValues(alpha: .12)
          : null,
    ),
    shape: WidgetStatePropertyAll(shape),
    minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 13)),
  );
  final type = base.textTheme;
  return base.copyWith(
    filledButtonTheme: FilledButtonThemeData(
      style: buttons.copyWith(
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) =>
              s.contains(WidgetState.disabled) ? colors.surfaceContainer : null,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled) ? colors.outline : null,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(style: buttons),
    textButtonTheme: TextButtonThemeData(style: buttons),
    chipTheme: base.chipTheme.copyWith(
      shape: shape,
      showCheckmark: false,
      backgroundColor: colors.surfaceContainer,
      selectedColor: colors.primaryContainer,
      secondaryLabelStyle: type.labelLarge?.copyWith(
        color: colors.onPrimaryContainer,
        fontWeight: FontWeight.w600,
      ),
      side: BorderSide.none,
    ),
    textTheme: type.copyWith(
      titleLarge: type.titleLarge?.copyWith(
        fontSize: 21,
        fontWeight: FontWeight.w700,
        letterSpacing: -.25,
        height: 1.2,
      ),
      titleMedium: type.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: 0,
        height: 1.25,
      ),
      bodyMedium: type.bodyMedium?.copyWith(letterSpacing: 0, height: 1.35),
      labelLarge: type.labelLarge?.copyWith(fontWeight: FontWeight.w600),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dashboardBackground,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
    ),
  );
}
