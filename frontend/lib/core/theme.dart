import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AppTheme {
  // Locked Global Theme: Sage Wellness (Pale Sage Ivory + Muted Forest Sage)
  static const Color lightBg = Color(0xFFE5E8CE);
  static const Color lightSurface = Color(0xFFFAFBF7);
  static const Color lightCard = Color(0xFFFAFBF7);
  static const Color lightBorder = Color(0xFFD4DAC2);
  static const Color lightPrimary = Color(0xFF789575);
  static const Color lightPrimaryDeep = Color(0xFF4D6B4B);
  static const Color lightPrimaryLight = Color(0xFF93AE90);
  static const Color lightSoftTint = Color(0xFFECEFD9);
  static const Color lightText = Color(0xFF1F2B21);
  static const Color lightSubText = Color(0xFF58695A);
  static const Color lightMutedText = Color(0xFF7D8E7E);

  // Muted Semantic Status Colors harmonized with Sage Wellness
  static const Color success = Color(0xFF3F7D58);
  static const Color warning = Color(0xFFB47B38);
  static const Color danger = Color(0xFFB84A4A);

  // Dark Theme Palette (retained for optional toggle)
  static const Color darkBg = Color(0xFF141A15);
  static const Color darkPrimary = Color(0xFF789575);
  static const Color darkAccent = Color(0xFF93AE90);
  static const Color darkCard = Color(0xFF1E261F);
  static const Color darkSecondaryCard = Color(0xFF263128);
  static const Color darkText = Color(0xFFF3F5EE);
  static const Color darkSubText = Color(0xFFAAB5A8);

  static ThemeData get lightTheme {
    return ThemeData(
      brightness: Brightness.light,
      useMaterial3: true,
      colorScheme: const ColorScheme.light(
        primary: lightPrimary,
        onPrimary: lightCard,
        secondary: lightPrimaryDeep,
        onSecondary: lightCard,
        surface: lightCard,
        onSurface: lightText,
        outline: lightBorder,
        error: danger,
        onError: lightCard,
      ),
      primaryColor: lightPrimary,
      scaffoldBackgroundColor: lightBg,
      canvasColor: lightBg,
      cardColor: lightCard,
      dividerColor: lightBorder,
      cardTheme: CardThemeData(
        color: lightCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: lightBorder),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: lightSoftTint,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: lightBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: lightBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: lightPrimary, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: danger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: danger, width: 1.6),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: lightCard,
        foregroundColor: lightText,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          statusBarBrightness: Brightness.light,
        ),
        iconTheme: IconThemeData(color: lightText),
        titleTextStyle: TextStyle(
          color: lightText,
          fontSize: 20,
          fontWeight: FontWeight.bold,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: lightPrimary,
          foregroundColor: lightCard,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: lightPrimaryDeep,
          side: const BorderSide(color: lightBorder),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: lightPrimary,
        foregroundColor: lightCard,
        elevation: 2,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: lightCard,
        surfaceTintColor: Colors.transparent,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: lightPrimaryDeep,
        contentTextStyle: const TextStyle(
          color: lightCard,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
        behavior: SnackBarBehavior.floating,
        elevation: 4,
        insetPadding: const EdgeInsets.fromLTRB(36, 0, 36, 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: BorderSide(
            color: lightCard.withValues(alpha: 0.35),
            width: 1.2,
          ),
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: lightCard,
        selectedItemColor: lightPrimary,
        unselectedItemColor: lightMutedText,
      ),
    );
  }

  static ThemeData get darkTheme {
    return ThemeData(
      brightness: Brightness.dark,
      primaryColor: darkPrimary,
      scaffoldBackgroundColor: darkBg,
      cardTheme: const CardThemeData(color: darkCard),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: darkText),
        titleTextStyle: TextStyle(
          color: darkText,
          fontSize: 20,
          fontWeight: FontWeight.bold,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: darkPrimary,
          foregroundColor: darkText,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: darkCard,
        selectedItemColor: darkAccent,
        unselectedItemColor: darkSubText,
      ),
    );
  }
}
