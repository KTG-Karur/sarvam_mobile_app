import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sarvam/constant/api.dart';
import 'package:sarvam/theme/brand_theme.dart';

/// Fetches the active brand theme from GET /api/branding/theme (no login
/// required) and exposes it as a reactive value so the app rebuilds when
/// the admin changes the theme on the web.
///
/// Cache rules:
///  - Stored per server URL in SharedPreferences so Sarvam and GCPL never
///    share colours.
///  - Applied immediately from cache on start; fetched in the background.
///  - Re-fetched on app resume, at most once every 15 minutes.
///  - On error or offline: cache is kept; no cache → built-in defaults.
class BrandThemeService extends GetxService {
  static BrandThemeService get to => Get.find();

  final Rx<BrandTheme> theme = BrandTheme.defaults.obs;

  /// Network URL for the company logo-icon, with updatedAt as cache-buster.
  String get logoUrl =>
      '${Api.baseUrl}/api/branding/asset/logo-icon?v=${theme.value.updatedAt}';

  /// Network URL for the full company logo (symbol + name), shown on the
  /// splash screen, with updatedAt as cache-buster.
  String get logoWordmarkUrl =>
      '${Api.baseUrl}/api/branding/asset/logo-wordmark?v=${theme.value.updatedAt}';

  static const Duration _refreshInterval = Duration(minutes: 15);
  static const String _prefKeyPrefix = 'brand_theme_cache_';

  DateTime? _lastFetchAt;

  static String _cacheKey(String serverUrl) =>
      '$_prefKeyPrefix${Uri.parse(serverUrl).host}';

  /// Must be called once at app start (before navigation). Loads the cache
  /// immediately, then fetches in the background — never delays the splash.
  Future<BrandThemeService> init() async {
    _applyCache(Api.baseUrl);
    _fetchInBackground(Api.baseUrl);
    return this;
  }

  /// Called when the user switches company on the login screen.
  /// Applies that company's cached theme immediately, then re-fetches.
  void onCompanyChanged(String serverUrl) {
    _applyCache(serverUrl);
    _fetchInBackground(serverUrl);
  }

  /// Called on app resume. Re-fetches at most once every 15 minutes.
  void onAppResume() {
    final last = _lastFetchAt;
    if (last != null && DateTime.now().difference(last) < _refreshInterval) {
      return;
    }
    _fetchInBackground(Api.baseUrl);
  }

  void _applyCache(String serverUrl) {
    try {
      // SharedPreferences is async but we need a sync read here.
      // We use the already-initialised instance if available; otherwise
      // the fetch will apply the result when it completes.
      SharedPreferences.getInstance().then((prefs) {
        final raw = prefs.getString(_cacheKey(serverUrl));
        if (raw == null || raw.isEmpty) return;
        final json = jsonDecode(raw) as Map<String, dynamic>;
        theme.value = BrandTheme.fromJson(json);
      });
    } catch (e) {
      if (kDebugMode) debugPrint('BrandThemeService: cache read error: $e');
    }
  }

  void _fetchInBackground(String serverUrl) {
    _fetch(serverUrl).catchError((Object e) {
      if (kDebugMode) debugPrint('BrandThemeService: fetch error: $e');
    });
  }

  Future<void> _fetch(String serverUrl) async {
    try {
      final uri = Uri.parse('$serverUrl/api/branding/theme');
      final response =
          await http.get(uri).timeout(const Duration(seconds: 10));
      _lastFetchAt = DateTime.now();
      if (response.statusCode != 200) return;
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (body['success'] != true) return;
      final data = body['data'];
      if (data == null) return; // no active preset — keep current theme
      if (data is! Map<String, dynamic>) return;
      final fetched = BrandTheme.fromJson(data);
      theme.value = fetched;
      // Persist so next launch uses it immediately.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey(serverUrl), jsonEncode(fetched.toJson()));
    } catch (e) {
      if (kDebugMode) debugPrint('BrandThemeService: fetch failed: $e');
      // Keep whatever is already applied (cache or defaults).
    }
  }
}
