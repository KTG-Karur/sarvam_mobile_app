import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sarvam/constant/api.dart';
import 'package:sarvam/services/device_identity.dart';
import 'package:sarvam/services/device_session.dart';
import 'package:sarvam/services/tracking_log.dart';

/// What happened to tracking on this phone (service stopped, permission lost,
/// uploads failing...), queued on the phone and shown on the web next to the
/// route. It is what explains a hole in a route.
///
/// Nothing here may ever stop or slow down tracking, so every call swallows its
/// own errors.
class TrackingDiagnostics {
  TrackingDiagnostics._();

  static const _table = 'tracking_diagnostics';
  static const _statePrefix = 'tracking_state_';
  static const _maxRows = 500;
  static const _batchSize = 100;
  static const Duration _maxAge = Duration(days: 7);
  static final Random _random = Random();
  static Database? _db;

  static Future<Database> _open() async {
    final existing = _db;
    if (existing != null) return existing;
    final dir = await getDatabasesPath();
    return _db = await openDatabase(
      '$dir/tracking_diagnostics.db',
      version: 1,
      onCreate: (db, version) => db.execute('''
        CREATE TABLE $_table (
          id              INTEGER PRIMARY KEY AUTOINCREMENT,
          client_event_id TEXT NOT NULL UNIQUE,
          type            TEXT NOT NULL,
          occurred_at     TEXT NOT NULL,
          detail          TEXT,
          user_id         TEXT NOT NULL
        )
      '''),
    );
  }

  /// The event as the server takes it.
  @visibleForTesting
  static Map<String, dynamic> event(
    String type,
    DateTime occurredAt,
    String clientEventId, [
    String? detail,
  ]) => {
    'type': type,
    'occurredAt': occurredAt.toUtc().toIso8601String(),
    'clientEventId': clientEventId,
    if (detail != null && detail.isNotEmpty)
      'detail': detail.length > 300 ? detail.substring(0, 300) : detail,
  };

  /// Queues one event for the signed-in employee.
  static Future<void> record(String type, {String? detail}) async {
    TrackingLog.add('event $type${detail == null ? '' : ' ($detail)'}');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final userId = prefs.getString('userId') ?? '';
      if (userId.isEmpty) return;
      final now = DateTime.now();
      final id =
          '${now.microsecondsSinceEpoch.toRadixString(36)}-'
          '${_random.nextInt(0x7fffffff).toRadixString(36)}';
      final entry = event(type, now, id, detail);
      final db = await _open();
      await db.insert(_table, {
        'client_event_id': id,
        'type': type,
        'occurred_at': entry['occurredAt'],
        'detail': entry['detail'],
        'user_id': userId,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      await db.delete(
        _table,
        where: 'occurred_at < ? OR id <= (SELECT MAX(id) FROM $_table) - $_maxRows',
        whereArgs: [now.toUtc().subtract(_maxAge).toIso8601String()],
      );
    } catch (e) {
      TrackingLog.add('event $type not saved: $e');
    }
  }

  /// Which event, if any, a check of one condition calls for. A condition that
  /// is fine the first time it is seen is not news.
  @visibleForTesting
  static String? changeEvent({
    required bool? previous,
    required bool isBad,
    required String badType,
    required String goodType,
  }) {
    if (previous == isBad) return null;
    if (isBad) return badType;
    return previous == null ? null : goodType;
  }

  /// Records [badType] / [goodType] when the condition [key] changes. Returns
  /// true when something was recorded.
  static Future<bool> recordChange(
    String key, {
    required bool isBad,
    required String badType,
    required String goodType,
    String? detail,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final userId = prefs.getString('userId') ?? '';
      if (userId.isEmpty) return false;
      final stateKey = '$_statePrefix${key}_$userId';
      final type = changeEvent(
        previous: prefs.getBool(stateKey),
        isBad: isBad,
        badType: badType,
        goodType: goodType,
      );
      await prefs.setBool(stateKey, isBad);
      if (type == null) return false;
      await record(type, detail: isBad ? detail : null);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Sends what is queued for the signed-in employee. Returns the removal
  /// message when the server says this phone no longer holds the account.
  static Future<String?> upload() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final token = prefs.getString('accessToken') ?? '';
      final userId = prefs.getString('userId') ?? '';
      if (token.isEmpty || userId.isEmpty) return null;
      final db = await _open();
      final rows = await db.query(
        _table,
        where: 'user_id = ?',
        whereArgs: [userId],
        orderBy: 'id ASC',
        limit: _batchSize,
      );
      if (rows.isEmpty) return null;
      final response = await http
          .post(
            Uri.parse(Api.trackingDiagnosticsUrl),
            headers: DeviceIdentity.trackingHeaders(prefs, token),
            body: jsonEncode({
              'events': [
                for (final r in rows)
                  {
                    'type': r['type'],
                    'occurredAt': r['occurred_at'],
                    'clientEventId': r['client_event_id'],
                    if (r['detail'] != null) 'detail': r['detail'],
                  },
              ],
            }),
          )
          .timeout(const Duration(seconds: 10));
      final code = response.statusCode;
      // 400: would never be accepted. Anything else is retried later.
      if (code == 201 || code == 200 || code == 400) {
        final ids = rows.map((r) => r['id']).toList();
        final marks = List.filled(ids.length, '?').join(',');
        await db.delete(_table, where: 'id IN ($marks)', whereArgs: ids);
      }
      return DeviceSession.removalMessage(code, response.body);
    } catch (e) {
      TrackingLog.add('events not uploaded: $e');
      return null;
    }
  }
}
