import 'dart:io' as io;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The ids this phone sends to the server.
///
/// [deviceId] is unique to the phone (`aid:` ANDROID_ID, `ios:`
/// identifierForVendor). [legacyDeviceId] is what older app versions sent (on
/// Android the BUILD id, which many phones share); the server uses it once, to
/// recognise an already registered phone after the app update.
typedef DeviceIds = ({String deviceId, String? legacyDeviceId});

class DeviceIdentity {
  DeviceIdentity._();

  /// Header the server reads on tracking uploads.
  static const header = 'x-device-id';

  /// The background service has no channel to the native side, so the id is
  /// left here for it.
  static const prefsKey = 'tracking_device_id';

  static const _channel = MethodChannel('com.ktg.sarvam/device');

  static bool isUnique(String? id) =>
      id != null && RegExp(r'^(aid|ios):.+').hasMatch(id);

  /// Builds the ids from what the platform returned.
  @visibleForTesting
  static DeviceIds compose({
    required String prefix,
    String? uniqueId,
    String? legacyId,
  }) {
    final unique = (uniqueId ?? '').trim();
    final legacy = (legacyId ?? '').trim();
    if (unique.isNotEmpty) {
      return (
        deviceId: '$prefix:$unique',
        legacyDeviceId: legacy.isEmpty ? null : legacy,
      );
    }
    return (
      deviceId: legacy.isEmpty ? 'unknown_device' : legacy,
      legacyDeviceId: null,
    );
  }

  static Future<DeviceIds> _read() async {
    final info = DeviceInfoPlugin();
    try {
      if (kIsWeb) {
        final web = await info.webBrowserInfo;
        final vendor = web.vendor ?? '';
        return compose(
          prefix: 'web',
          legacyId: vendor.isNotEmpty ? '${vendor}_${web.userAgent}' : web.userAgent,
        );
      }
      if (io.Platform.isAndroid) {
        String? androidId;
        try {
          androidId = await _channel.invokeMethod<String>('androidId');
        } catch (e) {
          debugPrint('Could not read the Android id: $e');
        }
        return compose(
          prefix: 'aid',
          uniqueId: androidId,
          legacyId: (await info.androidInfo).id,
        );
      }
      if (io.Platform.isIOS) {
        final vendorId = (await info.iosInfo).identifierForVendor;
        return compose(prefix: 'ios', uniqueId: vendorId, legacyId: vendorId);
      }
      if (io.Platform.isWindows) {
        return compose(prefix: 'win', legacyId: (await info.windowsInfo).deviceId);
      }
      if (io.Platform.isMacOS) {
        return compose(prefix: 'mac', legacyId: (await info.macOsInfo).systemGUID);
      }
      if (io.Platform.isLinux) {
        return compose(prefix: 'linux', legacyId: (await info.linuxInfo).machineId);
      }
    } catch (e) {
      debugPrint('Error retrieving native device identifier: $e');
    }
    return compose(prefix: 'aid');
  }

  /// Reads the ids from the phone (never from a saved copy, which a backup
  /// could have carried over from another phone) and saves them.
  static Future<DeviceIds> refresh() async {
    final ids = await _read();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('deviceId', ids.deviceId);
      if (isUnique(ids.deviceId)) {
        await prefs.setString(prefsKey, ids.deviceId);
      } else {
        await prefs.remove(prefsKey);
      }
    } catch (e) {
      debugPrint('Could not save the device id: $e');
    }
    return ids;
  }

  /// Headers for a tracking upload.
  static Map<String, String> trackingHeaders(
    SharedPreferences prefs,
    String token,
  ) {
    final id = prefs.getString(prefsKey);
    return {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
      if (isUnique(id)) header: id!,
    };
  }
}
