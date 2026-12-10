import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const dashboardBackground = Color(0xff081421);

const dashboardSystemBars = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemStatusBarContrastEnforced: false,
  systemNavigationBarColor: dashboardBackground,
  systemNavigationBarDividerColor: Colors.transparent,
  systemNavigationBarIconBrightness: Brightness.light,
  systemNavigationBarContrastEnforced: false,
);

ThemeData sharkDuckTheme() {
  const colors = ColorScheme.dark(
    primary: Color(0xff77deef),
    onPrimary: Color(0xff05282f),
    primaryContainer: Color(0xff153744),
    onPrimaryContainer: Color(0xffbbf5fd),
    secondary: Color(0xffffb27e),
    onSecondary: Color(0xff371d0e),
    secondaryContainer: Color(0xff3a2b25),
    onSecondaryContainer: Color(0xffffd1ad),
    surface: Color(0xff122437),
    onSurface: Color(0xffeff7ff),
    onSurfaceVariant: Color(0xffa9bdcf),
    surfaceContainerLow: Color(0xff0e1d2d),
    surfaceContainer: Color(0xff122437),
    surfaceContainerHigh: Color(0xff1a3045),
    surfaceContainerHighest: Color(0xff20394f),
    outline: Color(0xff6b8396),
    outlineVariant: Color(0xff30485d),
    error: Color(0xffffae9e),
    onError: Color(0xff3e120c),
  );
  final base = ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: dashboardBackground,
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  final buttons = ButtonStyle(
    shape: WidgetStatePropertyAll(shape),
    minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 13)),
  );
  final type = base.textTheme;
  return base.copyWith(
    filledButtonTheme: FilledButtonThemeData(style: buttons),
    outlinedButtonTheme: OutlinedButtonThemeData(style: buttons),
    textButtonTheme: TextButtonThemeData(style: buttons),
    chipTheme: base.chipTheme.copyWith(
      shape: shape,
      showCheckmark: false,
      backgroundColor: colors.surfaceContainerLow,
      selectedColor: colors.primaryContainer,
      side: BorderSide.none,
    ),
    textTheme: type.copyWith(
      titleLarge: type.titleLarge?.copyWith(
        fontSize: 21,
        fontWeight: FontWeight.w700,
        letterSpacing: -.25,
        height: 1.15,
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
      fillColor: colors.surfaceContainerLow,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}
