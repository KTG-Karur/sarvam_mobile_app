import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui';

import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sarvam/constant/api.dart';
import 'package:sarvam/services/app_permission_service.dart';
import 'package:sarvam/services/device_identity.dart';
import 'package:sarvam/services/device_session.dart';
import 'package:sarvam/services/tracking_diagnostics.dart';
import 'package:sarvam/services/tracking_log.dart';
import 'package:sarvam/services/tracking_outbox.dart';
import 'package:sarvam/services/tracking_upload_rules.dart';
import 'package:sarvam/services/tracking_watchdog.dart';

/// Background-service entry point. Must be a top-level function so the
/// plugin can resolve it from a callback handle inside the service isolate;
/// a private static method there is silently never invoked.
@pragma('vm:entry-point')
void trackingServiceEntryPoint(ServiceInstance service) =>
    TrackingService._onStart(service);

enum _UploadOutcome { done, retryLater, deviceRemoved }

/// Live Tracking — records GPS + battery fixes while an employee is punched in,
/// continuing in the background (Android foreground service; best-effort on
/// iOS), and uploads them to `/api/hr/tracking/ping` in batches. Started/
/// stopped from [reconcilePunchPrefs] so it always mirrors the server's
/// punched-in/out truth rather than a single screen's lifecycle.
///
/// Every fix is written to the local SQLite [TrackingOutbox] first and removed
/// only after the server has answered for it, so a killed app, a dead network or
/// a restart loses nothing. A watchdog ([TrackingWatchdog]) restarts the service
/// if the phone's battery manager kills it while the employee is still on shift.
///
/// Fire-and-forget by design (matches the web/mobile contract): a failed
/// upload is retried later, never surfaced to the user, and never blocks a punch.
/// See docs/live_tracking_mobile_spec.md.
class TrackingService {
  TrackingService._();

  static const _notificationId = 8420;

  /// Pre-outbox queue (a JSON list in SharedPreferences). Imported once, then removed.
  static const _legacyQueueKey = 'pending_live_tracking_pings_v1';
  static const _permissionChannel = MethodChannel(
    'com.ktg.sarvam/tracking_permissions',
  );

  /// Written when tracking starts (today's date) and cleared when it stops. The
  /// watchdog only restarts the service while this says "tracking is meant to run today".
  static const _shouldRunKey = 'tracking_should_run_date';

  /// Last time the service isolate proved it is alive (a fix or a heartbeat tick).
  static const _lastAliveKey = 'tracking_last_alive_ms';

  /// The watchdog restarts the service when it has been silent for this long.
  /// The heartbeat fires every 90-180 s, so this is several missed heartbeats.
  static const Duration _watchdogSilence = Duration(minutes: 5);

  /// A new route point is uploaded only after this much real-world movement.
  /// This prevents a stationary employee's current GPS coordinate from being
  /// repeatedly added to the route. The initial punch-in location is still
  /// always recorded.
  static const int _minimumMovementMeters = 30;

  /// Fixes at least this accurate are always used (the punch-in point is exempt
  /// from accuracy rules so a route always has a start).
  static const int _maxAccuracyMeters = 25;

  /// A weaker fix, up to the server's own limit, is used only when nothing has
  /// been stored for [_weakFixAfter]: a rough point is better than a hole.
  static const int _weakAccuracyMeters = 100;
  static const Duration _weakFixAfter = Duration(seconds: 90);

  /// When the GPS stream has delivered nothing for this long, a position is
  /// asked for directly. Android can stop delivering without any error.
  static const Duration _streamSilence = Duration(seconds: 90);

  /// Whether a fix of this accuracy is worth keeping, given how long ago the
  /// last one was stored (null when none has been).
  @visibleForTesting
  static bool isAccuracyUsable(double accuracy, Duration? sinceStored) {
    if (accuracy <= _maxAccuracyMeters) return true;
    if (accuracy > _weakAccuracyMeters) return false;
    return sinceStored == null || sinceStored >= _weakFixAfter;
  }

  /// When nothing has been captured for this long (a phone sitting still sends
  /// nothing under the 30 m rule), one fresh fix is recorded as an `IDLE_PING`.
  /// It tells the server the app is alive and where the employee is, so a quiet
  /// stretch can be told apart from tracking that died.
  /// The server shows an employee as offline after 15 minutes of silence, so
  /// this plus [_flushInterval] must stay well under that.
  static const Duration _heartbeatInterval = Duration(minutes: 5);

  /// Fixes are uploaded together: at least this often while any are waiting...
  static const Duration _flushInterval = Duration(minutes: 5);

  /// ...immediately once this many are waiting...
  static const int _flushThreshold = 40;

  /// ...and never more than this many in one request (the server allows 500).
  static const int _batchSize = 200;

  static final Random _random = Random();

  /// Unique per fix and kept with it in the outbox, so a retried upload
  /// (lost response, replay) is recognised by the server and stored once.
  static String _newPingId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
      '${_random.nextInt(0x7fffffff).toRadixString(36)}';

  static bool _configured = false;
  static bool _debugRestartDone = false;

  /// Lifecycle logging that also shows in profile/release builds (view with
  /// `adb logcat -s flutter`). The background service runs in its own isolate,
  /// so its output is easy to miss unless every step reports in.
  static void _log(String message) {
    // ignore: avoid_print
    print('Tracking: $message');
    TrackingLog.add(message); // temporarily enabled
  }

  static String _todayKey() {
    final now = DateTime.now();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '${now.year}-$month-$day';
  }

  /// The moment the GPS fix was taken. Phones deliver buffered fixes in bursts,
  /// so stamping with "now" gave dozens of fixes hundreds of metres apart the
  /// same timestamp and the server threw them away as impossible jumps. A clock
  /// that is clearly wrong falls back to now.
  /// A cached (last-known) fix may stand in for the first point only when it is
  /// at most [_maxFallbackAge] old and no vaguer than [_weakAccuracyMeters].
  /// The phone's own clock is the reference, so a fix whose timestamp is
  /// missing or in the future is not trusted either.
  static const Duration _maxFallbackAge = Duration(minutes: 2);

  @visibleForTesting
  static bool isFallbackFixUsable(Position position, {DateTime? now}) {
    final age = (now ?? DateTime.now()).difference(position.timestamp.toLocal());
    if (age.isNegative && age.abs() > const Duration(seconds: 30)) return false;
    if (age > _maxFallbackAge) return false;
    return position.accuracy <= _weakAccuracyMeters;
  }

  static DateTime _capturedAt(Position position) {
    final now = DateTime.now().toUtc();
    final fixTime = position.timestamp.toUtc();
    final skew = fixTime.difference(now).abs();
    return skew > const Duration(hours: 12) ? now : fixTime;
  }

  static Future<void> _markShouldRun(bool on) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (on) {
        await prefs.setString(_shouldRunKey, _todayKey());
      } else {
        await prefs.remove(_shouldRunKey);
      }
    } catch (_) {
      // Never let bookkeeping stop tracking.
    }
  }

  /// Moves fixes left in the old SharedPreferences queue into the outbox, once.
  static Future<void> _migrateLegacyQueue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.getString(_legacyQueueKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        for (final entry in decoded.whereType<Map>()) {
          final payload = Map<String, dynamic>.from(entry);
          final id = (payload['clientPingId'] as String?) ?? _newPingId();
          payload['clientPingId'] = id;
          final captured = DateTime.tryParse(
            (payload['capturedAt'] as String?) ?? '',
          );
          await TrackingOutbox.add(
            clientPingId: id,
            capturedAtMs: (captured ?? DateTime.now().toUtc())
                .millisecondsSinceEpoch,
            payload: jsonEncode(payload),
            userId: '',
          );
        }
      }
      await prefs.remove(_legacyQueueKey);
      _log('imported the old queue into the outbox');
    } catch (e) {
      _log('legacy queue import skipped: $e');
    }
  }

  /// Uploads [rows] (oldest first) as one batch and removes the rows the server
  /// has answered for (see [decideBatch]). Anything temporary (no network, 401
  /// expired token, 408, 429, 5xx) keeps the rows for the next attempt.
  static const int _maxSplits = 20;

  /// Why the server says this phone lost the account; set with
  /// [_UploadOutcome.deviceRemoved].
  static String _removedMessage = DeviceSession.defaultMessage;

  static Future<http.Response> _post(
    String body,
    String token,
    Duration timeout,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    return http
        .post(
          Uri.parse(Api.trackingPingUrl),
          headers: DeviceIdentity.trackingHeaders(prefs, token),
          body: body,
        )
        .timeout(timeout);
  }

  /// Applies a decision to the outbox.
  static Future<_UploadOutcome> _apply(UploadDecision decision) async {
    await TrackingOutbox.delete(decision.delete);
    await TrackingOutbox.markAttempt(decision.couldNotStore);
    await TrackingOutbox.pruneExcessAttempts(
      decision.couldNotStore,
      maxAttempts: 50,
    );
    if (decision.rejected.isNotEmpty) {
      final reasons = decision.rejected.entries
          .map((e) => '${e.value} x ${e.key}')
          .join('; ');
      _log('server refused fixes: $reasons');
      await TrackingDiagnostics.record('POINTS_REJECTED', detail: reasons);
    }
    final removed = decision.removedMessage;
    if (removed != null) {
      _removedMessage = removed;
      return _UploadOutcome.deviceRemoved;
    }
    await TrackingOutbox.markAttempt(decision.unanswered);
    return decision.madeNoProgress
        ? _UploadOutcome.retryLater
        : _UploadOutcome.done;
  }

  static Future<_UploadOutcome> _uploadBatch(
    List<TrackingOutboxRow> rows,
    String token, {
    int splitCount = 0,
  }) async {
    final ids = rows.map((r) => r.id).toList();
    try {
      final response = await _post(
        '[${rows.map((r) => r.payload).join(',')}]',
        token,
        const Duration(seconds: 20),
      );
      final code = response.statusCode;
      final ok = code >= 200 && code < 300;
      final invalid = code == 400 || code == 422;
      if (DeviceSession.removalMessage(code, response.body) != null ||
          ok ||
          (invalid && batchResults(response.body) != null)) {
        if (ok) _logBatchResult(response.body, rows.length);
        return await _apply(decideBatch(code, response.body, rows));
      }
      if (invalid) return await _uploadOneByOne(rows, token);
      // 500 on a batch of more than one: split in halves so one bad row
      // cannot block the rest. Limit total splits per run.
      if (code == 500 && rows.length > 1 && splitCount < _maxSplits) {
        _log('500 on batch of ${rows.length}: splitting in halves');
        final mid = rows.length ~/ 2;
        final left = rows.sublist(0, mid);
        final right = rows.sublist(mid);
        final r1 = await _uploadBatch(left, token, splitCount: splitCount + 1);
        if (r1 == _UploadOutcome.deviceRemoved) return r1;
        final r2 = await _uploadBatch(right, token, splitCount: splitCount + 1);
        if (r2 == _UploadOutcome.deviceRemoved) return r2;
        return (r1 == _UploadOutcome.done && r2 == _UploadOutcome.done)
            ? _UploadOutcome.done
            : _UploadOutcome.retryLater;
      }
      // 401, 403, 408, 429, 502, 503, 504 → retry with backoff.
      _log('upload will retry (status $code)');
      await TrackingOutbox.markAttempt(ids);
      return _UploadOutcome.retryLater;
    } catch (e) {
      _log('upload will retry ($e)');
      await TrackingOutbox.markAttempt(ids);
      return _UploadOutcome.retryLater;
    }
  }

  static Future<_UploadOutcome> _uploadOneByOne(
    List<TrackingOutboxRow> rows,
    String token,
  ) async {
    for (final row in rows) {
      try {
        final response = await _post(
          row.payload,
          token,
          const Duration(seconds: 15),
        );
        final outcome = await _apply(
          decideSingle(response.statusCode, response.body, row),
        );
        if (outcome != _UploadOutcome.done) return outcome;
      } catch (_) {
        await TrackingOutbox.markAttempt([row.id]);
        return _UploadOutcome.retryLater;
      }
    }
    return _UploadOutcome.done;
  }

  static void _logBatchResult(String body, int sent) {
    try {
      final decoded = jsonDecode(body);
      final data = decoded is Map ? decoded['data'] : null;
      if (data is Map) {
        _log(
          'uploaded $sent (stored ${(data['pings'] ?? 0) + (data['events'] ?? 0)}, '
          'duplicate ${data['duplicates'] ?? 0}, invalid ${data['invalid'] ?? 0})',
        );
        return;
      }
    } catch (_) {}
    _log('uploaded $sent');
  }

  /// Tells the server location is switched off (since [offSince]) or back on
  /// (null). Returns false when it should be tried again, e.g. no internet.
  static Future<bool> _reportLocationState(DateTime? offSince) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final token = prefs.getString('accessToken') ?? '';
      if (token.isEmpty) return false;
      final response = await http
          .post(
            Uri.parse(Api.trackingDeviceStatusUrl),
            headers: DeviceIdentity.trackingHeaders(prefs, token),
            body: jsonEncode({
              'locationOff': offSince != null,
              if (offSince != null) 'since': offSince.toIso8601String(),
            }),
          )
          .timeout(const Duration(seconds: 10));
      final code = response.statusCode;
      // A removed phone is dealt with by the next upload, which signs it out.
      // 400 / 404 (an older server) will not succeed on a retry either.
      return (code >= 200 && code < 300) || code == 400 || code == 404;
    } catch (_) {
      return false;
    }
  }

  /// Registers the background service definition. Cheap and idempotent —
  /// call once from `main()` before any [start]/[stop] call. Does not start
  /// the service or request any permission by itself.
  static Future<void> init() async {
    if (_configured) return;
    final service = FlutterBackgroundService();
    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: trackingServiceEntryPoint,
        autoStart: false,
        isForegroundMode: true,
        // Do not supply a custom channel ID here. The Android plugin creates
        // its own FOREGROUND_DEFAULT channel synchronously before calling
        // startForeground; a missing custom channel caused release APKs to
        // crash after MPIN with CannotPostForegroundServiceNotificationException.
        initialNotificationTitle: 'Sarvam',
        initialNotificationContent: 'Tracking your location while on duty',
        foregroundServiceNotificationId: _notificationId,
        foregroundServiceTypes: [AndroidForegroundType.location],
      ),
      iosConfiguration: IosConfiguration(
        autoStart: false,
        onForeground: trackingServiceEntryPoint,
        // iOS suspends this quickly once backgrounded; there is no reliable
        // continuous background GPS loop without a location-triggered
        // background mode, which this app does not request. Best-effort only.
        onBackground: null,
      ),
    );
    _configured = true;
  }

  /// Starts (or no-ops if already running) the punched-in tracking loop.
  /// Requests "always" location permission on-device; if that is denied the
  /// service still starts and simply degrades to foreground-only pings
  /// (never blocks or fails the punch flow that called it).
  static Future<void> start() async {
    try {
      _log('start() requested');
      if (await DeviceSession.pending() != null) {
        _log('not starting: this phone was removed from the account');
        return;
      }
      await init();
      final service = FlutterBackgroundService();
      var running = await service.isRunning();
      // Nothing left over from an earlier launch, so no recycle is needed.
      if (!running) _debugRestartDone = true;
      if (running && kDebugMode && !_debugRestartDone) {
        // The service isolate keeps the code it was launched with, so a hot
        // reload/restart leaves a stale one behind. Recycle it once per app
        // launch so debug runs always use the current code.
        _debugRestartDone = true;
        _log('restarting leftover service to pick up current code');
        service.invoke('stopService');
        for (var i = 0; i < 20 && running; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          running = await service.isRunning();
        }
      }
      if (running) {
        unawaited(AppPermissionService.remindIfLocationIncomplete());
        unawaited(_recordBatteryState());
        _log('service is already running — flushing on resume');
        await _markShouldRun(true);
        await TrackingWatchdog.schedule();
        // App opened/resumed while service was running: upload immediately.
        service.invoke('flushNow');
        return;
      }

      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        _log('location service is disabled');
        unawaited(AppPermissionService.remindIfLocationIncomplete());
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _log('location permission denied ($permission)');
        unawaited(AppPermissionService.remindIfLocationIncomplete());
        return;
      }
      if (defaultTargetPlatform == TargetPlatform.android) {
        // Oppo/Android battery management can terminate even foreground GPS
        // work after the task is swiped away. The reminder below explains it
        // and opens the battery screen; declining never blocks punch-in.
        await _recordBatteryState();
      }

      if (defaultTargetPlatform == TargetPlatform.android) {
        // A denied notification permission does not prevent Android from
        // running a foreground service. Keep capturing the route; Android
        // exposes the service notice in Task Manager in that case.
        await _permissionChannel.invokeMethod<bool>(
          'requestNotificationPermission',
        );
      }

      await service.startService();
      await _markShouldRun(true);
      await TrackingWatchdog.schedule();
      _log('background service started');
      unawaited(AppPermissionService.remindIfLocationIncomplete());
    } catch (e) {
      _log('start error: $e');
    }
  }

  /// Reports whether the phone's battery saver may still stop tracking. Only the
  /// app (not the background service) can ask Android.
  static Future<void> _recordBatteryState() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final exempt = await _permissionChannel.invokeMethod<bool>(
        'isIgnoringBatteryOptimizations',
      );
      if (exempt == null) return;
      await TrackingDiagnostics.recordChange(
        'battery',
        isBad: !exempt,
        badType: 'BATTERY_RESTRICTED',
        goodType: 'BATTERY_UNRESTRICTED',
      );
    } catch (e) {
      _log('battery state unknown: $e');
    }
  }

  /// Asks the already-running background tracking service to upload pending
  /// points immediately, without stopping it. Used before opening a fuel
  /// claim form, so the day's distance is already on the server when the
  /// server computes the claim (mobile-app-corrections, Claim guide 8.6) —
  /// waits up to [wait] for the upload to land, best-effort only: this is a
  /// nudge, not a guarantee the sync has finished by the time it returns. A
  /// no-op if the service isn't running (e.g. the employee hasn't punched in
  /// today).
  static Future<void> flushNow({Duration wait = const Duration(seconds: 2)}) async {
    try {
      final service = FlutterBackgroundService();
      if (await service.isRunning()) {
        service.invoke('flushNow');
        await Future<void>.delayed(wait);
      }
    } catch (e) {
      _log('flushNow error: $e');
    }
  }

  /// Stops the tracking loop. Safe to call even if it never started. The
  /// service uploads whatever is still waiting before it shuts down.
  static Future<void> stop() async {
    try {
      // Cleared first, so the watchdog can never bring the service back after
      // a punch-out.
      await _markShouldRun(false);
      await TrackingWatchdog.cancel();
      final service = FlutterBackgroundService();
      if (await service.isRunning()) {
        service.invoke('stopService');
      }
    } catch (e) {
      _log('stop error: $e');
    }
  }

  /// Flushes pending points (up to the caller's timeout) then stops the service.
  /// Used by logout so points are uploaded before the token is cleared.
  static Future<void> flushAndStop() async {
    try {
      await _markShouldRun(false);
      await TrackingWatchdog.cancel();
      final service = FlutterBackgroundService();
      if (await service.isRunning()) {
        // Ask the service to flush and stop; stopService handler flushes first.
        service.invoke('stopService');
        // Wait for the service to actually stop (up to the caller's timeout).
        for (var i = 0; i < 60; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          if (!await service.isRunning()) break;
        }
      }
    } catch (e) {
      _log('flushAndStop error: $e');
    }
  }

  /// Called by the watchdog task (a separate, short-lived isolate): if tracking
  /// is meant to be running today but the service has gone silent and is no
  /// longer running, start it again. Needs no network and no UI.
  static Future<void> restartIfStopped() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.getString(_shouldRunKey) != _todayKey()) return; // not tracking today
    if ((prefs.getString('accessToken') ?? '').isEmpty) return; // logged out
    if (await DeviceSession.pending() != null) return; // phone removed
    final lastAlive = prefs.getInt(_lastAliveKey) ?? 0;
    final silentFor = DateTime.now().millisecondsSinceEpoch - lastAlive;
    if (silentFor < _watchdogSilence.inMilliseconds) return;

    await init();
    final service = FlutterBackgroundService();
    if (await service.isRunning()) return; // alive but quiet (e.g. GPS off): restarting would not help
    _log('watchdog: service was not running, starting it again');
    await TrackingDiagnostics.record(
      'SERVICE_RESTARTED',
      detail: lastAlive == 0
          ? null
          : 'silent for ${Duration(milliseconds: silentFor).inMinutes} min',
    );
    await service.startService();
  }

  @pragma('vm:entry-point')
  static void _onStart(ServiceInstance service) async {
    DartPluginRegistrant.ensureInitialized();
    _log('service isolate started');

    // Load tenant URL in background isolate
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedUrl = prefs.getString('selected_company_url');
      if (savedUrl != null && savedUrl.isNotEmpty) {
        Api.setBaseUrl(savedUrl);
        _log('base URL set to $savedUrl');
      }
    } catch (e) {
      _log('failed to load tenant URL: $e');
    }

    if (service is AndroidServiceInstance) {
      service.setAsForegroundService();
    }

    Position? lastUploadedPosition;
    DateTime? lastCaptureAt;
    var lastFlushAt = DateTime.fromMillisecondsSinceEpoch(0);
    var lastPruneAt = DateTime.fromMillisecondsSinceEpoch(0);
    var nextFlushAllowed = DateTime.fromMillisecondsSinceEpoch(0);
    var backoff = Duration.zero;
    var flushing = false;
    StreamSubscription<List<ConnectivityResult>>? connectivitySubscription;
    StreamSubscription<Position>? positionSubscription;
    Timer? flushTimer;
    Timer? heartbeatTimer;
    Timer? silenceTimer;
    var lastStreamFixAt = DateTime.now();
    var stopping = false;
    var removed = false;
    final uploadHealth = UploadHealth();
    // Fixes are handled one at a time, in the order received: the position
    // stream can hand over a burst, and overlapping calls raced on the
    // last-uploaded position.
    Future<void> chain = Future<void>.value();

    Future<void> touchAlive() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(_lastAliveKey, DateTime.now().millisecondsSinceEpoch);
      } catch (_) {}
    }

    void stopListening() {
      stopping = true;
      silenceTimer?.cancel();
      flushTimer?.cancel();
      heartbeatTimer?.cancel();
      connectivitySubscription?.cancel();
      positionSubscription?.cancel();
    }

    /// The server says another phone holds the account (or the Admin removed
    /// this one): stop tracking for good. Fixes it refused stay on the phone.
    Future<void> shutDownRemoved(String message) async {
      if (removed) return;
      removed = true;
      _log('stopping: $message');
      stopListening();
      await DeviceSession.markRemoved(message);
      await _markShouldRun(false);
      await TrackingWatchdog.cancel();
      service.invoke('deviceRemoved'); // signs the open app out
      service.stopSelf();
    }

    /// Sends everything waiting, oldest first, in batches. One run at a time.
    /// [force] ignores the retry back-off (used on reconnect and on shutdown).
    Future<void> flush({bool force = false}) async {
      if (flushing || removed) return;
      if (!force && DateTime.now().isBefore(nextFlushAllowed)) return;
      flushing = true;
      try {
        final prefs = await SharedPreferences.getInstance();
        // The app (a different isolate) refreshes the access token; pick up its copy.
        await prefs.reload();
        final token = prefs.getString('accessToken') ?? '';
        if (token.isEmpty) return;
        final userId = prefs.getString('userId') ?? '';
        if (DateTime.now().difference(lastPruneAt) > const Duration(hours: 1)) {
          lastPruneAt = DateTime.now();
          final removed = await TrackingOutbox.prune(userId: userId);
          if (removed > 0) _log('outbox: dropped $removed old fixes');
        }
        while (true) {
          final rows = await TrackingOutbox.oldest(_batchSize, userId: userId);
          if (rows.isEmpty) {
            backoff = Duration.zero;
            break;
          }
          final outcome = await _uploadBatch(rows, token);
          if (outcome == _UploadOutcome.deviceRemoved) {
            await shutDownRemoved(_removedMessage);
            return;
          }
          if (outcome == _UploadOutcome.retryLater) {
            if (uploadHealth.failed(DateTime.now())) {
              final waiting = await TrackingOutbox.count(userId: userId);
              await TrackingDiagnostics.record(
                'UPLOAD_FAILING',
                detail: '$waiting fixes waiting',
              );
            }
            backoff = backoff == Duration.zero
                ? const Duration(seconds: 15)
                : Duration(seconds: min(backoff.inSeconds * 2, 300));
            nextFlushAllowed = DateTime.now().add(backoff);
            break;
          }
          backoff = Duration.zero;
          nextFlushAllowed = DateTime.fromMillisecondsSinceEpoch(0);
          if (uploadHealth.succeeded()) {
            await TrackingDiagnostics.record('UPLOAD_RECOVERED');
          }
          if (rows.length < _batchSize) break;
        }
        lastFlushAt = DateTime.now();
        final refused = await TrackingDiagnostics.upload();
        if (refused != null) await shutDownRemoved(refused);
      } catch (e) {
        _log('flush error: $e');
      } finally {
        flushing = false;
      }
    }

    /// Decides whether a fix is worth keeping, and if so stores it in the
    /// outbox (never sends it directly), then triggers a flush when due.
    Future<void> capture(
      Position position, {
      required bool isInitialPoint,
      bool isHeartbeat = false,
    }) async {
      String currentUserId = '';
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        // Skip only when nobody is signed in at all (no userId anywhere).
        final userId = prefs.getString('userId') ?? '';
        if (userId.isEmpty) {
          _log('fix skipped (no signed-in user)');
          return;
        }
        // userId is captured here and passed through to the outbox so points
        // are always attributed to the right employee, even during a refresh.
        currentUserId = userId;

        if (position.isMocked) {
          _log('point skipped (mock location detected)');
          return;
        }

        if (!isInitialPoint) {
          // Between buildings or indoors the receiver reports fixes tens of
          // metres off. Uploading them draws the route down streets the
          // employee never walked, so drop them and wait for a better fix.
          final last = lastCaptureAt;
          if (!isAccuracyUsable(
            position.accuracy,
            last == null ? null : DateTime.now().difference(last),
          )) {
            _log(
              'point skipped (poor GPS accuracy '
              '${position.accuracy.toStringAsFixed(0)}m)',
            );
            return;
          }
        }

        // A heartbeat is recorded precisely because the employee has not
        // moved, so the minimum-movement rule does not apply to it.
        if (!isInitialPoint && !isHeartbeat && lastUploadedPosition != null) {
          final movedMeters = Geolocator.distanceBetween(
            lastUploadedPosition!.latitude,
            lastUploadedPosition!.longitude,
            position.latitude,
            position.longitude,
          );
          // Movement smaller than the fix's own error is jitter, not travel.
          final requiredMeters = position.accuracy > _minimumMovementMeters
              ? position.accuracy
              : _minimumMovementMeters.toDouble();
          if (movedMeters < requiredMeters) {
            _log(
              'point skipped (${movedMeters.toStringAsFixed(0)}m < '
              '${requiredMeters.toStringAsFixed(0)}m)',
            );
            return;
          }
        }

        double? batteryPercent;
        try {
          batteryPercent = (await Battery().batteryLevel).toDouble();
        } catch (_) {}

        final capturedAt = _capturedAt(position);
        final id = _newPingId();
        final payload = <String, dynamic>{
          'clientPingId': id,
          'latitude': position.latitude,
          'longitude': position.longitude,
          'accuracyMeters': position.accuracy,
          if (batteryPercent != null) 'batteryPercent': batteryPercent,
          'activityType': isHeartbeat ? 'IDLE_PING' : 'EN_ROUTE',
          'capturedAt': capturedAt.toIso8601String(),
        };
        await TrackingOutbox.add(
          clientPingId: id,
          capturedAtMs: capturedAt.millisecondsSinceEpoch,
          payload: jsonEncode(payload),
          userId: currentUserId,
        );
        // Noted only now that the fix is stored: if the save above fails, the
        // 30 m rule and the heartbeat timer must not behave as if it was kept.
        // A heartbeat must not move the baseline the 30 m rule measures from.
        if (!isHeartbeat) lastUploadedPosition = position;
        lastCaptureAt = DateTime.now();
        unawaited(touchAlive());
        _log(
          'point stored (accuracy ${position.accuracy.toStringAsFixed(0)}m, '
          '${isHeartbeat ? 'IDLE_PING' : 'EN_ROUTE'})',
        );

        final pending = await TrackingOutbox.count(userId: currentUserId);
        final sinceFlush = DateTime.now().difference(lastFlushAt);
        if (isInitialPoint ||
            pending >= _flushThreshold ||
            sinceFlush >= _flushInterval) {
          unawaited(flush());
        }
      } catch (e) {
        _log('capture error: $e');
      }
    }

    service.on('stopService').listen((event) async {
      _log('service stopping');
      stopListening();
      await TrackingDiagnostics.record('SERVICE_STOPPED');
      // Last chance to upload the final stretch before the service goes away.
      // If an upload is already running, wait for it (flush() would return at
      // once and the service would stop in the middle of it), then flush once
      // more. The whole thing is limited to 10 seconds.
      try {
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (flushing && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        final timeLeft = deadline.difference(DateTime.now());
        if (timeLeft > Duration.zero) {
          await flush(force: true).timeout(timeLeft);
        }
      } catch (_) {}
      service.stopSelf();
    });
    // flushNow is sent when the app opens/resumes so points upload immediately.
    service.on('flushNow').listen((event) => unawaited(flush(force: true)));

    await _migrateLegacyQueue();
    unawaited(touchAlive());
    await TrackingDiagnostics.record('SERVICE_STARTED');

    // Record the punch-in position once. Subsequent points come from the
    // platform GPS stream only after at least 30m of movement.
    try {
      final initialPosition = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 30),
        ),
      );
      await capture(initialPosition, isInitialPoint: true);
    } on TimeoutException {
      // The phone's cached position can be from hours ago and a different
      // city (a train or bus ride, last night's stay). It is only a stand-in
      // for "now" when it is recent and reasonably precise; otherwise skip the
      // first point and let the live GPS stream supply the first real one.
      final fallback = await Geolocator.getLastKnownPosition();
      if (fallback != null && isFallbackFixUsable(fallback)) {
        await capture(fallback, isInitialPoint: true);
      } else {
        _log(
          fallback == null
              ? 'initial point skipped (GPS fix timed out)'
              : 'initial point skipped (cached fix too old or vague: '
                  '${DateTime.now().difference(fallback.timestamp.toLocal()).inSeconds.abs()}s old, '
                  '${fallback.accuracy.toStringAsFixed(0)}m)',
        );
      }
    } catch (error) {
      _log('initial point error: $error');
    }

    Future<void> listenToPositions() async {
      await positionSubscription?.cancel();
      if (stopping) return;
      positionSubscription =
          Geolocator.getPositionStream(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: _minimumMovementMeters,
            ),
          ).listen(
            (position) {
              lastStreamFixAt = DateTime.now();
              chain = chain.then(
                (_) => capture(position, isInitialPoint: false),
              );
            },
            onError: (Object error) => _log('GPS stream error: $error'),
          );
    }

    await listenToPositions();

    // A quiet stream means either the employee is standing still or Android has
    // stopped delivering. Ask for a position: the usual movement rule discards
    // it if nothing moved, and if the employee did move the stream is restarted.
    var checking = false;
    DateTime? locationOffSince;
    var locationStateUnsent = false;
    silenceTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      unawaited(touchAlive());
      if (checking) return;
      checking = true;
      try {
        // Location switched off / back on is shown on the web, so it is checked
        // on every tick and re-sent until the server has it.
        final enabled = await Geolocator.isLocationServiceEnabled();
        if (!enabled && locationOffSince == null) {
          locationOffSince = DateTime.now().toUtc();
          locationStateUnsent = true;
          _log('location is switched off');
          await TrackingDiagnostics.record('LOCATION_OFF');
        } else if (enabled && locationOffSince != null) {
          locationOffSince = null;
          locationStateUnsent = true;
          _log('location is back on');
          await TrackingDiagnostics.record('LOCATION_ON');
          await listenToPositions();
        }
        final permission = await Geolocator.checkPermission();
        await TrackingDiagnostics.recordChange(
          'permission',
          isBad: permission != LocationPermission.always,
          badType: 'PERMISSION_LOST',
          goodType: 'PERMISSION_RESTORED',
          detail: permission.name,
        );
        if (locationStateUnsent) {
          locationStateUnsent = !await _reportLocationState(locationOffSince);
        }
        if (!enabled ||
            DateTime.now().difference(lastStreamFixAt) < _streamSilence) {
          return;
        }
        final position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 20),
          ),
        );
        final previous = lastUploadedPosition;
        final movedMeters = previous == null
            ? 0.0
            : Geolocator.distanceBetween(
                previous.latitude,
                previous.longitude,
                position.latitude,
                position.longitude,
              );
        chain = chain.then((_) => capture(position, isInitialPoint: false));
        // Moved well past the stream's own 30 m step without hearing from it.
        if (movedMeters > max(position.accuracy, 100)) {
          _log(
            'GPS stream stalled (${movedMeters.toStringAsFixed(0)}m '
            'unreported): restarting it',
          );
          await listenToPositions();
        }
        lastStreamFixAt = DateTime.now();
      } catch (e) {
        _log('no GPS position: $e');
      } finally {
        checking = false;
      }
    });

    // Upload on a timer, and straight away when the network comes back (the
    // retry back-off is reset, because the connection has just changed).
    flushTimer = Timer.periodic(_flushInterval, (_) => unawaited(flush()));
    connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      results,
    ) {
      if (results.any((result) => result != ConnectivityResult.none)) {
        nextFlushAllowed = DateTime.fromMillisecondsSinceEpoch(0);
        backoff = Duration.zero;
        unawaited(flush());
      }
    });

    // Checked every minute: a timer as long as the interval could skip once and
    // leave nearly twice the interval without a point.
    heartbeatTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(touchAlive()); // the loop is running, even if there is no fix to record
      final last = lastCaptureAt;
      if (last != null && DateTime.now().difference(last) < _heartbeatInterval) {
        return; // something was recorded recently; no heartbeat needed
      }
      // Same single-file chain as real fixes, so a heartbeat never overlaps one.
      chain = chain.then((_) async {
        try {
          final position = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: 20),
            ),
          );
          await capture(position, isInitialPoint: false, isHeartbeat: true);
        } catch (e) {
          _log('heartbeat skipped: $e');
        }
      });
    });
  }
}
