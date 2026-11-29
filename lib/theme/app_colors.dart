import 'package:flutter/material.dart';
import 'package:sarvam/services/brand_theme_service.dart';

/// Convenience accessors for the active brand colours.
///
/// These read from [BrandThemeService] which is registered at app startup,
/// so they are safe to call from widgets and controllers alike.
/// Because [main.dart] wraps [GetMaterialApp] in an [Obx], any theme change
/// triggers a full widget-tree rebuild and every [AppColors] call returns the
/// new value automatically.
///
/// Do NOT use these for status/semantic colours (error red, warning amber,
/// paid/approved green, overdue red, neutral greys) — those must stay fixed.
class AppColors {
  AppColors._();

  static Color get primary => BrandThemeService.to.theme.value.primary;
  static Color get primaryDark => BrandThemeService.to.theme.value.primaryDark;
  static Color get primaryDarker =>
      BrandThemeService.to.theme.value.primaryDarker;
  static Color get primaryLight =>
      BrandThemeService.to.theme.value.primaryLight;
  static Color get primaryTint => BrandThemeService.to.theme.value.primaryTint;
  static Color get secondary => BrandThemeService.to.theme.value.secondary;
  static Color get navBg => BrandThemeService.to.theme.value.navBg;
  static Color get pageBg => BrandThemeService.to.theme.value.pageBg;
  static Color get foreground => BrandThemeService.to.theme.value.foreground;
  static Color get sidebarBg => BrandThemeService.to.theme.value.sidebarBg;
  static Color get sidebarText => BrandThemeService.to.theme.value.sidebarText;
}
