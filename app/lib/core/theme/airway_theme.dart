import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'airway_colors.dart';

class AirwayTheme {
  AirwayTheme._();

  static final ColorScheme _scheme = ColorScheme.fromSeed(
    seedColor: AirwayColors.primary,
    brightness: Brightness.light,
  ).copyWith(
    primary: AirwayColors.primary,
    onPrimary: Colors.white,
    secondary: AirwayColors.clay,
    onSecondary: Colors.white,
    surface: AirwayColors.surface,
    onSurface: AirwayColors.text,
    outline: AirwayColors.border,
    surfaceContainerLowest: AirwayColors.surface,
    surfaceContainerLow: AirwayColors.background,
  );

  static ThemeData get light {
    return ThemeData(
      useMaterial3: true,
      fontFamilyFallback: kIsWeb ? const ['AirwayDevanagari'] : null,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      brightness: Brightness.light,
      colorScheme: _scheme,
      scaffoldBackgroundColor: AirwayColors.background,
      hoverColor: AirwayColors.surfaceVariant,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: AirwayColors.text,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: AirwayColors.text,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AirwayColors.primary,
          foregroundColor: Colors.white,
          minimumSize: const Size(48, 52),
          shape: const ContinuousRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(16)),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AirwayColors.primary,
          minimumSize: const Size(48, 52),
          side: const BorderSide(color: AirwayColors.border),
          shape: const ContinuousRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(16)),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AirwayColors.primary,
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        fillColor: AirwayColors.surfaceVariant,
        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
          borderSide: BorderSide(color: AirwayColors.borderStrong),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
          borderSide: BorderSide(color: AirwayColors.primary, width: 2),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
      ),
      cardTheme: CardThemeData(
        color: AirwayColors.surface,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
          side: BorderSide(color: AirwayColors.border),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AirwayColors.surface,
        showDragHandle: true,
        shape: ContinuousRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AirwayColors.surface,
        indicatorColor: AirwayColors.primary.withValues(alpha: 0.16),
        iconTheme: WidgetStateProperty.resolveWith((states) =>
          IconThemeData(color: states.contains(WidgetState.selected)
              ? AirwayColors.primary : AirwayColors.textSecondary),
        ),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        showCloseIcon: true,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AirwayColors.surface,
        shape: const ContinuousRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(24)),
        ),
      ),
    );
  }
}
