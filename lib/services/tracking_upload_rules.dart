import 'dart:convert';

import 'package:sarvam/services/device_session.dart';
import 'package:sarvam/services/tracking_outbox.dart';

/// What to do with the queued fixes after the server (or something pretending to
/// be it) answered an upload. The rule: a fix leaves the phone's queue only when
/// the server has answered for that fix.
class UploadDecision {
  const UploadDecision({
    this.delete = const [],
    this.couldNotStore = const [],
    this.unanswered = const [],
    this.removedMessage,
    this.rejected = const {},
  });

  /// Stored, already stored, or refused for good.
  final List<int> delete;

  /// The server could not store these; retried a limited number of times.
  final List<int> couldNotStore;

  /// No answer for these; kept until they are answered or grow too old.
  final List<int> unanswered;

  /// Set when this phone no longer holds the account.
  final String? removedMessage;

  /// Why fixes were refused, with a count per reason.
  final Map<String, int> rejected;

  /// Nothing left the queue, so sending again straight away would loop.
  bool get madeNoProgress => delete.isEmpty;
}

Map<String, dynamic>? _json(String body) {
  try {
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

/// The per-fix results in a batch answer, or null when there are none.
List<dynamic>? batchResults(String body) {
  final data = _json(body)?['data'];
  final results = data is Map ? data['results'] : null;
  return results is List ? results : null;
}

/// Reads the answer to a batch upload of [rows] that has per-fix results, or
/// that removed the phone. Rows the answer does not mention are kept.
UploadDecision decideBatch(
  int status,
  String body,
  List<TrackingOutboxRow> rows,
) {
  final all = rows.map((r) => r.id).toList();
  final removed = DeviceSession.removalMessage(status, body);
  if (removed != null) {
    return UploadDecision(unanswered: all, removedMessage: removed);
  }
  final results = batchResults(body);
  if (results == null) return UploadDecision(unanswered: all);

  final delete = <int>{};
  final couldNotStore = <int>{};
  final rejected = <String, int>{};
  final byPingId = {for (final r in rows) r.clientPingId: r};
  for (final item in results.whereType<Map>()) {
    final pingId = item['clientPingId']?.toString();
    final index = item['index'];
    final row = pingId != null
        ? byPingId[pingId]
        : (index is int && index >= 0 && index < rows.length ? rows[index] : null);
    if (row == null) continue;
    final result = item['status']?.toString();
    if (result == 'accepted' || result == 'duplicate') {
      delete.add(row.id);
    } else if (result == 'invalid') {
      final reason = item['reason']?.toString() ?? 'unknown reason';
      if (reason.toLowerCase().contains('could not be stored')) {
        couldNotStore.add(row.id);
      } else {
        delete.add(row.id);
        rejected[reason] = (rejected[reason] ?? 0) + 1;
      }
    }
  }
  final data = _json(body)?['data'];
  return UploadDecision(
    delete: delete.toList(),
    couldNotStore: couldNotStore.toList(),
    unanswered: all
        .where((id) => !delete.contains(id) && !couldNotStore.contains(id))
        .toList(),
    removedMessage: data is Map && data['deviceRemoved'] == true
        ? DeviceSession.defaultMessage
        : null,
    rejected: rejected,
  );
}

/// Reads the answer to a single-fix upload.
UploadDecision decideSingle(int status, String body, TrackingOutboxRow row) {
  final removed = DeviceSession.removalMessage(status, body);
  if (removed != null) {
    return UploadDecision(unanswered: [row.id], removedMessage: removed);
  }
  final json = _json(body);
  if (status >= 200 && status < 300 && json?['success'] == true) {
    return UploadDecision(delete: [row.id]);
  }
  if ((status == 400 || status == 422) && json != null) {
    final reason = (json['error'] ?? json['message'])?.toString() ?? 'rejected';
    return UploadDecision(delete: [row.id], rejected: {reason: 1});
  }
  return UploadDecision(unanswered: [row.id]);
}

/// Notices uploads that keep failing, so it can be reported once rather than on
/// every attempt.
class UploadHealth {
  UploadHealth({this.reportAfter = const Duration(minutes: 15)});

  final Duration reportAfter;
  DateTime? _failingSince;
  bool _reported = false;

  /// True once per failing stretch, when it has lasted [reportAfter].
  bool failed(DateTime now) {
    final since = _failingSince ??= now;
    if (_reported || now.difference(since) < reportAfter) return false;
    return _reported = true;
  }

  /// True when this success ends a stretch that was reported.
  bool succeeded() {
    final wasReported = _reported;
    _failingSince = null;
    _reported = false;
    return wasReported;
  }
}
