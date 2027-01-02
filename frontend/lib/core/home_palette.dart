import 'package:flutter/material.dart';

/// Permanent Sage Wellness color palette for CareSense.
class HomePalette {
  final Color canvas;
  final Color surface;
  final Color border;
  final Color inputFill;
  final Color chipFill;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkMuted;
  final Color datePillText;
  final Color ctaFill;
  final Color ctaText;
  final Color accent;
  final Color accentDeep;
  final Color accentSoft;
  final Color headerWashColor;
  final double headerWashAlpha;
  final double avatarRingAlpha;
  final Color navActiveLabel;
  final Color navInactive;
  final Color success;
  final Color warning;
  final Color danger;
  final Color linkSecondary;
  final Color linkArrow;

  const HomePalette({
    required this.canvas,
    required this.surface,
    required this.border,
    required this.inputFill,
    required this.chipFill,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkMuted,
    required this.datePillText,
    required this.ctaFill,
    required this.ctaText,
    required this.accent,
    required this.accentDeep,
    required this.accentSoft,
    required this.headerWashColor,
    required this.headerWashAlpha,
    required this.avatarRingAlpha,
    required this.navActiveLabel,
    required this.navInactive,
    required this.success,
    required this.warning,
    required this.danger,
    required this.linkSecondary,
    required this.linkArrow,
  });

  /// Locked Sage Wellness palette (Pale Sage Ivory + Muted Forest Sage).
  static const HomePalette sageWellness = HomePalette(
    canvas: Color(0xFFE5E8CE),
    surface: Color(0xFFFAFBF7),
    border: Color(0xFFD4DAC2),
    inputFill: Color(0xFFECEFD9),
    chipFill: Color(0xFFECEFD9),
    inkPrimary: Color(0xFF1F2B21),
    inkSecondary: Color(0xFF58695A),
    inkMuted: Color(0xFF7D8E7E),
    datePillText: Color(0xFF58695A),
    ctaFill: Color(0xFF789575),
    ctaText: Color(0xFFFAFBF7),
    accent: Color(0xFF789575),
    accentDeep: Color(0xFF4D6B4B),
    accentSoft: Color(0xFFECEFD9),
    headerWashColor: Color(0xFF789575),
    headerWashAlpha: 0.12,
    avatarRingAlpha: 0.35,
    navActiveLabel: Color(0xFF1F2B21),
    navInactive: Color(0xFF7D8E7E),
    success: Color(0xFF3F7D58),
    warning: Color(0xFFB47B38),
    danger: Color(0xFFB84A4A),
    linkSecondary: Color(0xFF1F2B21),
    linkArrow: Color(0xFF4D6B4B),
  );

  /// Neutral Obsidian dark palette (Zomato-style charcoal + vibrant emerald).
  static const HomePalette obsidianSage = HomePalette(
    canvas: Color(0xFF121215),
    surface: Color(0xFF1C1D22),
    border: Color(0xFF2A2C34),
    inputFill: Color(0xFF25262E),
    chipFill: Color(0xFF25262E),
    inkPrimary: Color(0xFFFFFFFF),
    inkSecondary: Color(0xFF9A9AA6),
    inkMuted: Color(0xFF8E909E),
    datePillText: Color(0xFF9A9AA6),
    ctaFill: Color(0xFF2EB872),
    ctaText: Color(0xFFFFFFFF),
    accent: Color(0xFF2EB872),
    accentDeep: Color(0xFF34C77B),
    accentSoft: Color(0xFF1E1F25),
    headerWashColor: Color(0xFF2EB872),
    headerWashAlpha: 0.0,
    avatarRingAlpha: 0.35,
    navActiveLabel: Color(0xFFFFFFFF),
    navInactive: Color(0xFF8E909E),
    success: Color(0xFF34C77B),
    warning: Color(0xFFF5B951),
    danger: Color(0xFFFF7585),
    linkSecondary: Color(0xFF34C77B),
    linkArrow: Color(0xFF34C77B),
  );

  /// Active permanent app palette (light Sage & Cream).
  static const HomePalette active = sageWellness;

  /// Resolves the light Sage & Cream or dark Obsidian Sage palette from context.
  static HomePalette of(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark
        ? obsidianSage
        : sageWellness;
  }
}
