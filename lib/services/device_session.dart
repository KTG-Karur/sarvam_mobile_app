import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// One phone per account: recognises the server saying this phone no longer
/// holds the account, and remembers it until the app has signed out. Works in
/// the background-service isolate too, so it has no UI.
class DeviceSession {
  DeviceSession._();

  static const defaultMessage =
      'This phone was removed from your account. Please sign in again.';

  static const _tokenKey = 'device_removed_token';
  static const _messageKey = 'device_removed_message';

  /// The message to show when this response means the phone lost the account,
  /// otherwise null. [body] is the response body, as text or already decoded.
  static String? removalMessage(int? status, Object? body) {
    if (status != 401 && status != 403) return null;
    Object? decoded = body;
    if (body is String) {
      try {
        decoded = jsonDecode(body);
      } catch (_) {
        return null;
      }
    }
    if (decoded is! Map) return null;
    final code = decoded['code'];
    final removed = (status == 401 && code == 'DEVICE_REMOVED') ||
        (status == 403 && code == 'DEVICE_NOT_REGISTERED');
    if (!removed) return null;
    final message = (decoded['message'] ?? decoded['error'])?.toString() ?? '';
    return message.isEmpty ? defaultMessage : message;
  }

  /// Notes that the signed-in session was refused. Kept against the session's
  /// token, so it can never sign out a later sign-in.
  static Future<void> markRemoved(String message) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final token = prefs.getString('accessToken') ?? '';
    if (token.isEmpty) return;
    await prefs.setString(_tokenKey, token);
    await prefs.setString(_messageKey, message);
  }

  /// The message of a removal the app has not acted on yet, otherwise null.
  static Future<String?> pending() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final token = prefs.getString('accessToken') ?? '';
    if (token.isEmpty || prefs.getString(_tokenKey) != token) return null;
    return prefs.getString(_messageKey) ?? defaultMessage;
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    await prefs.remove(_messageKey);
  }
}
