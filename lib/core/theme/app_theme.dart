import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../constants/app_colors.dart';

/// `context.text.titleLarge` instead of `Theme.of(context).textTheme...`.
extension AppText on BuildContext {
  TextTheme get text => Theme.of(this).textTheme;
}

class AppTheme {
  static final ThemeData lightTheme = _build();

  // Each size asks google_fonts for its exact weight. Changing fontWeight on a
  // style afterwards gives a smeared, synthetic bold, so pick the slot that
  // already has the right weight instead of overriding it in a screen.
  static TextStyle _type(
    double size,
    FontWeight weight, {
    double height = 1.35,
    double spacing = 0,
    Color color = AppColors.ink,
  }) =>
      GoogleFonts.hankenGrotesk(
        fontSize: size,
        fontWeight: weight,
        height: height,
        letterSpacing: spacing,
        color: color,
      );

  static ThemeData _build() {
    final text = TextTheme(
      displaySmall: _type(40, FontWeight.w700, height: 1.05, spacing: -1.4),
      headlineMedium: _type(32, FontWeight.w700, height: 1.1, spacing: -1),
      headlineSmall: _type(22, FontWeight.w700, height: 1.2, spacing: -0.5),
      titleLarge: _type(19, FontWeight.w600, height: 1.25, spacing: -0.2),
      titleMedium: _type(17, FontWeight.w700, height: 1.25, spacing: -0.2),
      titleSmall: _type(15, FontWeight.w600, height: 1.25),
      bodyLarge: _type(19, FontWeight.w500, height: 1.22),
      bodyMedium: _type(15, FontWeight.w400, height: 1.4),
      bodySmall: _type(13, FontWeight.w400, color: AppColors.muted),
      labelLarge: _type(17, FontWeight.w600, height: 1.2),
      labelMedium: _type(14, FontWeight.w600, height: 1.15),
      labelSmall: _type(12, FontWeight.w600, height: 1.25),
    );

    const scheme = ColorScheme.light(
      primary: AppColors.ink,
      onPrimary: Colors.white,
      secondary: AppColors.ink,
      onSecondary: Colors.white,
      surface: Colors.white,
      onSurface: AppColors.ink,
      onSurfaceVariant: AppColors.muted,
      surfaceContainerHighest: AppColors.wash,
      outline: AppColors.outline,
      outlineVariant: AppColors.line,
      error: AppColors.danger,
    );

    final mainAction = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(64, 54)),
      elevation: const WidgetStatePropertyAll(0),
      shape: const WidgetStatePropertyAll(StadiumBorder()),
      textStyle: WidgetStatePropertyAll(text.labelLarge),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled) ? AppColors.wash : AppColors.ink,
      ),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled) ? AppColors.muted : Colors.white,
      ),
      overlayColor: WidgetStatePropertyAll(Colors.white.withValues(alpha: 0.16)),
    );

    return ThemeData(
      visualDensity: VisualDensity.standard,
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.background,
      textTheme: text,
      dividerTheme: const DividerThemeData(color: AppColors.line, thickness: 1, space: 1),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.ink,
        circularTrackColor: Colors.transparent,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.background,
        surfaceTintColor: Colors.transparent,
        foregroundColor: AppColors.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleSpacing: 20, // lines up with the page content
        titleTextStyle: text.headlineSmall,
      ),
      filledButtonTheme: FilledButtonThemeData(style: mainAction),
      elevatedButtonTheme: ElevatedButtonThemeData(style: mainAction),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.ink,
          minimumSize: const Size(64, 54),
          side: const BorderSide(color: AppColors.outline),
          shape: const StadiumBorder(),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.ink,
          minimumSize: const Size(48, 48),
          shape: const StadiumBorder(),
          textStyle: text.titleSmall,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        titleTextStyle: text.headlineSmall,
        contentTextStyle: text.bodyMedium,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: AppColors.outline,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.ink,
        contentTextStyle: text.bodyMedium?.copyWith(color: Colors.white),
        actionTextColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.panel)),
      ),
    );
  }
}
