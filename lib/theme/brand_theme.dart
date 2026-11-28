import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Parses a CSS hex color string (#037f35 or 037f35) into a Flutter Color.
/// Returns [fallback] when the string is missing or not a valid 6-digit hex.
Color hexColor(String? value, Color fallback) {
  final hex = value?.replaceFirst('#', '') ?? '';
  final n = hex.length == 6 ? int.tryParse(hex, radix: 16) : null;
  return n == null ? fallback : Color(0xFF000000 | n);
}

/// Readable text colour on a themed background (matches the web rule).
Color onColor(Color bg) =>
    (0.2126 * bg.r + 0.7152 * bg.g + 0.0722 * bg.b) > 0.55
        ? const Color(0xFF0A0A0A)
        : Colors.white;

/// The active brand theme fetched from GET /api/branding/theme.
/// All fields fall back to the app's built-in defaults when the server
/// returns null or the app is offline.
class BrandTheme {
  const BrandTheme({
    required this.id,
    required this.updatedAt,
    required this.primary,
    required this.primaryDark,
    required this.primaryDarker,
    required this.primaryLight,
    required this.primaryTint,
    required this.secondary,
    required this.navBg,
    required this.pageBg,
    required this.foreground,
    required this.sidebarBg,
    required this.sidebarText,
    required this.companyNameShort,
    required this.companyNameFull,
  });

  final String id;
  final String updatedAt;
  final Color primary;
  final Color primaryDark;
  final Color primaryDarker;
  final Color primaryLight;
  final Color primaryTint;
  final Color secondary;
  final Color navBg;
  final Color pageBg;
  final Color foreground;
  final Color sidebarBg;
  final Color sidebarText;
  final String companyNameShort;
  final String companyNameFull;

  /// Built-in defaults — the current hardcoded app colours.
  static const BrandTheme defaults = BrandTheme(
    id: '',
    updatedAt: '',
    primary: Color(0xFF0D6842),
    primaryDark: Color(0xFF0C5F34),
    primaryDarker: Color(0xFF10472A),
    primaryLight: Color(0xFF04a845),
    primaryTint: Color(0xFFE8F5E9),
    secondary: Color(0xFFfeb902),
    navBg: Colors.white,
    pageBg: Color(0xFFF8FAFC),
    foreground: Color(0xFF0F172A),
    sidebarBg: Color(0xFF10472A),
    sidebarText: Color(0xFFE8F5E9),
    companyNameShort: 'Sarvam',
    companyNameFull: 'Sarvam Group of companies',
  );

  factory BrandTheme.fromJson(Map<String, dynamic> json) {
    return BrandTheme(
      id: json['id']?.toString() ?? '',
      updatedAt: json['updatedAt']?.toString() ?? '',
      primary: hexColor(json['primaryColor'], defaults.primary),
      primaryDark: hexColor(json['primaryDark'], defaults.primaryDark),
      primaryDarker: hexColor(json['primaryDarker'], defaults.primaryDarker),
      primaryLight: hexColor(json['primaryLight'], defaults.primaryLight),
      primaryTint: hexColor(json['primaryTint'], defaults.primaryTint),
      secondary: hexColor(json['secondaryColor'], defaults.secondary),
      navBg: hexColor(json['navBg'], defaults.navBg),
      pageBg: hexColor(json['pageBg'], defaults.pageBg),
      foreground: hexColor(json['foregroundColor'], defaults.foreground),
      sidebarBg: hexColor(json['sidebarBg'], defaults.sidebarBg),
      sidebarText: hexColor(json['sidebarText'], defaults.sidebarText),
      companyNameShort:
          json['companyNameShort']?.toString() ?? defaults.companyNameShort,
      companyNameFull:
          json['companyNameFull']?.toString() ?? defaults.companyNameFull,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'updatedAt': updatedAt,
        'primaryColor': _toHex(primary),
        'primaryDark': _toHex(primaryDark),
        'primaryDarker': _toHex(primaryDarker),
        'primaryLight': _toHex(primaryLight),
        'primaryTint': _toHex(primaryTint),
        'secondaryColor': _toHex(secondary),
        'navBg': _toHex(navBg),
        'pageBg': _toHex(pageBg),
        'foregroundColor': _toHex(foreground),
        'sidebarBg': _toHex(sidebarBg),
        'sidebarText': _toHex(sidebarText),
        'companyNameShort': companyNameShort,
        'companyNameFull': companyNameFull,
      };

  static String _toHex(Color c) =>
      '#${(c.r * 255).round().toRadixString(16).padLeft(2, '0')}'
      '${(c.g * 255).round().toRadixString(16).padLeft(2, '0')}'
      '${(c.b * 255).round().toRadixString(16).padLeft(2, '0')}';
}

/// Flutter ThemeData built from a BrandTheme.
ThemeData themeFrom(BrandTheme b) => ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: b.primary).copyWith(
        primary: b.primary,
        onPrimary: onColor(b.primary),
        secondary: b.secondary,
        onSecondary: onColor(b.secondary),
      ),
      scaffoldBackgroundColor: b.pageBg,
      appBarTheme: AppBarTheme(
        backgroundColor: b.navBg,
        foregroundColor: onColor(b.navBg),
        elevation: 0,
      ),
      textTheme: GoogleFonts.poppinsTextTheme().apply(
        bodyColor: b.foreground,
        displayColor: b.foreground,
      ),
    );
