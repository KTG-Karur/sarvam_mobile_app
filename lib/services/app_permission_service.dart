import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Asks for every runtime permission the app needs up front (right after
/// install / first launch) instead of waiting for the first punch, so Live
/// Tracking and face punch never fail silently on a missing permission.
///
/// Safe to call on every launch: permissions that are already granted (or
/// permanently denied) show no dialog. Never throws — a denied permission must
/// not block login.
/// What still stops Live Tracking from working, most important first.
enum SetupIssue { locationOff, notAllTheTime, notPrecise, batteryOptimised }

class AppPermissionService {
  AppPermissionService._();

  static const _channel = MethodChannel('com.ktg.sarvam/tracking_permissions');
  static const _batteryPromptedKey = 'battery_exemption_prompted_v1';

  static Future<void> requestStartupPermissions() async {
    try {
      await _requestLocation();
      if (defaultTargetPlatform == TargetPlatform.android) {
        await _channel.invokeMethod<bool>('requestNotificationPermission');
        await _channel.invokeMethod<bool>('requestCameraPermission');
        await _requestBatteryExemptionOnce();
      }
    } catch (e) {
      if (kDebugMode) debugPrint('AppPermissionService error: $e');
    }
  }

  static Future<void> _requestLocation() async {
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.always ||
        permission == LocationPermission.deniedForever) {
      return;
    }
    // Play's User Data policy requires an in-app prominent disclosure before
    // any runtime prompt for background location. Declining skips the OS
    // prompts entirely; features that need location ask again when used.
    if (!await _showLocationDisclosure()) return;

    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    // Background ("Allow all the time") is a separate second prompt on
    // Android 10+; Live Tracking needs it once the app is minimised.
    if (permission == LocationPermission.whileInUse) {
      await Geolocator.requestPermission();
    }
  }

  static Future<bool> _showLocationDisclosure() async {
    final accepted = await Get.dialog<bool>(
      PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Location access'),
          content: const SingleChildScrollView(
            child: Text(
              'Sarvam collects location data to enable attendance punch-in/out, '
              'live tracking of field visits, and geotagging of member '
              'verification, collection and disbursement entries, '
              'even when the app is closed or not in use.\n\n'
              'Background location is collected only while you are punched in, '
              'and stops automatically when you punch out. It is shared only '
              'with your authorised managers at Sarvam and is never used for '
              'advertising.\n\n'
              'On the next screen, choose "Allow all the time" to enable live '
              'tracking.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: const Text('No thanks'),
            ),
            FilledButton(
              onPressed: () => Get.back(result: true),
              child: const Text('Continue'),
            ),
          ],
        ),
      ),
      barrierDismissible: false,
    );
    return accepted ?? false;
  }

  /// A check is running (the app opening and resuming can overlap).
  static bool _checking = false;

  /// What still stops Live Tracking from working properly, or null when the
  /// location setup is complete.
  @visibleForTesting
  static String? locationProblem({
    required bool serviceEnabled,
    required LocationPermission permission,
    required bool precise,
  }) {
    if (!serviceEnabled) {
      return 'Location is turned off on this phone. Turn it on.';
    }
    if (permission != LocationPermission.always) {
      return 'Open Permissions, then Location, and choose "Allow all the time".';
    }
    if (!precise) {
      return 'Open Permissions, then Location, and turn on "Use precise location".';
    }
    return null;
  }

  /// What is still missing for Live Tracking right now, shown as a bar on every
  /// screen (see TrackingSetupBar). Null when all is set, or when signed out.
  static final setupIssue = ValueNotifier<SetupIssue?>(null);

  static Future<SetupIssue?> _findIssue() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    final permission = await Geolocator.checkPermission();
    final granted =
        permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;
    final precise =
        !granted ||
        await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.precise;
    if (!serviceEnabled) return SetupIssue.locationOff;
    if (permission != LocationPermission.always) return SetupIssue.notAllTheTime;
    if (!precise) return SetupIssue.notPrecise;
    final exempt = await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
    if (exempt == false) return SetupIssue.batteryOptimised;
    return null;
  }

  /// Re-reads the phone's settings and updates the bar.
  static Future<SetupIssue?> refreshStatus() async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final issue = await _signedIn() ? await _findIssue() : null;
      setupIssue.value = issue;
      return issue;
    } catch (e) {
      if (kDebugMode) debugPrint('Permission check error: $e');
      return setupIssue.value;
    }
  }

  /// The short line on the bar.
  static String barText(SetupIssue issue) => switch (issue) {
        SetupIssue.locationOff => 'Location is off. Tap to turn it on.',
        SetupIssue.notAllTheTime =>
          'Location is not "Allow all the time". Tap to fix.',
        SetupIssue.notPrecise => 'Precise location is off. Tap to fix.',
        SetupIssue.batteryOptimised =>
          'Battery optimisation can stop live tracking. Tap to fix.',
      };

  static String _explain(SetupIssue issue) => switch (issue) {
        SetupIssue.batteryOptimised =>
          'Battery optimisation is on for Sarvam, so the phone can stop live '
              'tracking while you are on duty.\n\n$batteryHelp',
        SetupIssue.locationOff =>
          'Sarvam records your location for attendance and live tracking.\n\n'
              'Location is turned off on this phone. Turn it on.',
        SetupIssue.notAllTheTime =>
          'While you are punched in, Sarvam records your location for live '
              'tracking of field visits, even when the app is closed or not in '
              'use.\n\nOn the next screen choose "Allow all the time".',
        SetupIssue.notPrecise =>
          'Live tracking needs your exact location.\n\nOn the next screen turn on '
              '"Use precise location".',
      };

  /// Called every time the app opens or comes back to the screen while signed
  /// in, and when Live Tracking starts. Android does not let an app switch these
  /// on itself: this explains what is missing and opens the settings screen
  /// where the employee can set it. Location first, then battery optimisation.
  /// "Later" only closes the message; the bar stays and the next check asks again.
  static Future<void> remindIfLocationIncomplete() async {
    if (defaultTargetPlatform != TargetPlatform.android || _checking) return;
    _checking = true;
    try {
      final issue = await refreshStatus();
      if (issue == null) return;
      // No await between this check and showing, so only one can be open.
      if (Get.context == null || Get.isDialogOpen == true) return;
      final open = await Get.dialog<bool>(
        AlertDialog(
          title: Text(issue == SetupIssue.batteryOptimised
              ? 'Battery setting needed'
              : 'Location setup needed'),
          content: Text(_explain(issue)),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: const Text('Later'),
            ),
            FilledButton(
              onPressed: () => Get.back(result: true),
              child: const Text('Open settings'),
            ),
          ],
        ),
        barrierDismissible: false,
      );
      if (open == true) await fix(issue);
    } catch (e) {
      if (kDebugMode) debugPrint('Permission reminder error: $e');
    } finally {
      _checking = false;
    }
  }

  /// Signed in on this phone (the reminders are for employees, not the login screen).
  static Future<bool> _signedIn() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return (prefs.getString('accessToken') ?? '').isNotEmpty;
  }

  /// The check run when the app opens or resumes (nothing when signed out).
  static Future<void> remindIfSignedIn() => remindIfLocationIncomplete();

  /// Opens the settings screen that fixes [issue] (the current one if null).
  static Future<void> fix([SetupIssue? issue]) async {
    issue ??= await refreshStatus();
    try {
      switch (issue) {
        case null:
          return;
        case SetupIssue.locationOff:
          await Geolocator.openLocationSettings();
        case SetupIssue.notAllTheTime:
          await _openLocationPermission(await Geolocator.checkPermission());
        case SetupIssue.notPrecise:
          await Geolocator.openAppSettings();
        case SetupIssue.batteryOptimised:
          // Falls back to the battery list, then app info, when a screen does not show.
          await _channel.invokeMethod<bool>('openBatterySettings');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Open settings error: $e');
    }
  }

  /// Takes the employee to this app's location permission. With "While using
  /// the app" granted, asking for background location on its own makes Android
  /// 11+ open the app's own location page ("Allow all the time"). Android skips
  /// that page when it will not ask again: then the app's info page is opened
  /// instead (Permissions > Location).
  static Future<void> _openLocationPermission(LocationPermission permission) async {
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.whileInUse) {
      // Opens the app's location page, or app info when Android will not.
      await _channel.invokeMethod<bool>('requestBackgroundLocation');
      return;
    }
    if (permission == LocationPermission.always) return;
    await Geolocator.openAppSettings();
  }

  @visibleForTesting
  static const batteryHelp =
      'Tap "Allow" on the next screen. If a list opens instead, choose Sarvam '
      'and pick "Don\'t optimise" (on some phones: Battery > "Unrestricted").';

  /// The battery-optimisation screen is a full settings dialog, so show it only
  /// once per install rather than on every launch.
  static Future<void> _requestBatteryExemptionOnce() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_batteryPromptedKey) ?? false) return;
    await prefs.setBool(_batteryPromptedKey, true);
    await _channel.invokeMethod<bool>('requestBatteryOptimizationExemption');
  }
}
