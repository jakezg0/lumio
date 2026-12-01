import 'package:flutter/material.dart';

class AirbnbColors {
  static const Color rausch = Color(0xFFFF385C);
  static const Color rauschDark = Color(0xFFE31C5F);
  static const Color rauschSoft = Color(0xFFFFF0F2);
  static const Color hof = Color(0xFF222222);
  static const Color foggy = Color(0xFF717171);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceSubtle = Color(0xFFF7F7F7);
  static const Color border = Color(0xFFDDDDDD);
  static const Color borderLight = Color(0xFFEBEBEB);
  static const Color error = Color(0xFFC13515);
  static const Color errorSoft = Color(0xFFFFF3F0);
}

ThemeData buildAirbnbTheme() {
  const colorScheme = ColorScheme(
    brightness: Brightness.light,
    primary: AirbnbColors.rausch,
    onPrimary: Colors.white,
    primaryContainer: AirbnbColors.rauschSoft,
    onPrimaryContainer: Color(0xFFB00F38),
    secondary: AirbnbColors.hof,
    onSecondary: Colors.white,
    secondaryContainer: Color(0xFFF1F1F1),
    onSecondaryContainer: AirbnbColors.hof,
    tertiary: Color(0xFF008A05),
    onTertiary: Colors.white,
    tertiaryContainer: Color(0xFFEBF7EC),
    onTertiaryContainer: Color(0xFF006404),
    error: AirbnbColors.error,
    onError: Colors.white,
    errorContainer: AirbnbColors.errorSoft,
    onErrorContainer: AirbnbColors.error,
    surface: AirbnbColors.surface,
    onSurface: AirbnbColors.hof,
    surfaceContainerLowest: AirbnbColors.surface,
    surfaceContainerLow: AirbnbColors.surfaceSubtle,
    surfaceContainer: AirbnbColors.surfaceSubtle,
    surfaceContainerHigh: Color(0xFFF0F0F0),
    surfaceContainerHighest: Color(0xFFEBEBEB),
    onSurfaceVariant: AirbnbColors.foggy,
    outline: AirbnbColors.border,
    outlineVariant: AirbnbColors.borderLight,
    shadow: Color(0x14000000),
    scrim: Color(0x52000000),
    inverseSurface: AirbnbColors.hof,
    onInverseSurface: Colors.white,
    inversePrimary: Color(0xFFFFB2BF),
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: AirbnbColors.surface,
    canvasColor: AirbnbColors.surface,
    dividerColor: AirbnbColors.borderLight,
    dividerTheme: const DividerThemeData(
      color: AirbnbColors.borderLight,
      thickness: 1,
      space: 1,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: AirbnbColors.surface,
      foregroundColor: AirbnbColors.hof,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: AirbnbColors.hof,
        fontSize: 21,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
      ),
      iconTheme: IconThemeData(color: AirbnbColors.hof),
    ),
    cardTheme: CardThemeData(
      color: AirbnbColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AirbnbColors.borderLight, width: 1),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: AirbnbColors.hof,
      textColor: AirbnbColors.hof,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AirbnbColors.surfaceSubtle,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      hintStyle: const TextStyle(color: AirbnbColors.foggy),
      labelStyle: const TextStyle(color: AirbnbColors.foggy),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: AirbnbColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: AirbnbColors.borderLight),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: AirbnbColors.hof, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: AirbnbColors.error),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: AirbnbColors.error, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AirbnbColors.rausch,
        foregroundColor: Colors.white,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        textStyle: const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 14,
          letterSpacing: -0.1,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AirbnbColors.hof,
        side: const BorderSide(color: AirbnbColors.border),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        textStyle: const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 14,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AirbnbColors.hof,
        textStyle: const TextStyle(
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: AirbnbColors.rausch,
      foregroundColor: Colors.white,
      elevation: 3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AirbnbColors.surface,
      selectedColor: AirbnbColors.hof,
      secondarySelectedColor: AirbnbColors.hof,
      disabledColor: AirbnbColors.surfaceSubtle,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      side: const BorderSide(color: AirbnbColors.border),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
      ),
      labelStyle: WidgetStateTextStyle.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          );
        }
        return const TextStyle(
          color: AirbnbColors.hof,
          fontWeight: FontWeight.w500,
          fontSize: 13,
        );
      }),
      secondaryLabelStyle: const TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w600,
        fontSize: 13,
      ),
      checkmarkColor: Colors.white,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        side: const WidgetStatePropertyAll(
          BorderSide(color: AirbnbColors.border),
        ),
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return AirbnbColors.hof;
          }
          return AirbnbColors.surface;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return Colors.white;
          }
          return AirbnbColors.hof;
        }),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: AirbnbColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      indicatorColor: AirbnbColors.rauschSoft,
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: AirbnbColors.rausch, size: 24);
        }
        return const IconThemeData(color: AirbnbColors.foggy, size: 24);
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const TextStyle(
            color: AirbnbColors.rausch,
            fontWeight: FontWeight.w700,
            fontSize: 12,
          );
        }
        return const TextStyle(
          color: AirbnbColors.foggy,
          fontWeight: FontWeight.w500,
          fontSize: 12,
        );
      }),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AirbnbColors.surface,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: AirbnbColors.border,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AirbnbColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
      ),
      titleTextStyle: const TextStyle(
        color: AirbnbColors.hof,
        fontSize: 19,
        fontWeight: FontWeight.w700,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AirbnbColors.hof,
      contentTextStyle: const TextStyle(color: Colors.white),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
      ),
    ),
  );
}

InputDecoration airbnbPillSearchDecoration({
  required String hintText,
  Widget? prefixIcon,
  Widget? suffixIcon,
}) {
  return InputDecoration(
    hintText: hintText,
    filled: true,
    fillColor: AirbnbColors.surface,
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(999),
      borderSide: const BorderSide(color: AirbnbColors.borderLight),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(999),
      borderSide: const BorderSide(color: AirbnbColors.borderLight),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(999),
      borderSide: const BorderSide(color: AirbnbColors.hof, width: 1.5),
    ),
  );
}
