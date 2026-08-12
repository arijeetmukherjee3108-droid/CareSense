import 'package:flutter/material.dart';

class AppTheme {
  // Light Theme Palette
  static const Color lightBg = Color(0xFFF5F7F6);
  static const Color lightPrimary = Color(0xFF126E68);
  static const Color lightCard = Colors.white;

  // Dark Theme Palette
  static const Color darkBg = Color(0xFF0F1413);
  static const Color darkPrimary = Color(0xFF126E68);
  static const Color darkAccent = Color(0xFF27C7B8);
  static const Color darkCard = Color(0xFF18201F);
  static const Color darkSecondaryCard = Color(0xFF1E2B3D);
  static const Color darkText = Color(0xFFF5F7F6);
  static const Color darkSubText = Color(0xFFA9B5B3);

  static ThemeData get lightTheme {
    return ThemeData(
      brightness: Brightness.light,
      primaryColor: lightPrimary,
      scaffoldBackgroundColor: lightBg,
      cardTheme: const CardThemeData(color: lightCard),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: Colors.black87),
        titleTextStyle: TextStyle(color: Colors.black87, fontSize: 20, fontWeight: FontWeight.bold),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: lightPrimary,
          foregroundColor: Colors.white,
        ),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: Colors.white,
        selectedItemColor: lightPrimary,
        unselectedItemColor: Colors.grey[400],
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
        titleTextStyle: TextStyle(color: darkText, fontSize: 20, fontWeight: FontWeight.bold),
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