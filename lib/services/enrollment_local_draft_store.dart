import 'dart:convert';

import 'package:sarvam/services/secure_session_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One unsaved enrollment kept on this phone.
class EnrollmentLocalDraft {
  const EnrollmentLocalDraft({required this.savedAt, required this.body});

  final DateTime savedAt;

  /// Same shape as the `POST /api/clients/draft` body.
  final Map<String, dynamic> body;
}

/// Autosaved enrollments on this phone, so typing never calls the server.
/// Holds Aadhaar / PAN / bank details, hence the encrypted platform storage.
/// Kept per signed-in user (phones can be shared) and per member mobile number.
class EnrollmentLocalDraftStore {
  EnrollmentLocalDraftStore({
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
    Future<void> Function(String key)? delete,
    Future<String> Function()? userId,
    DateTime Function()? now,
  }) : _read = read ?? SecureSessionService.readSecret,
       _write = write ?? SecureSessionService.writeSecret,
       _delete = delete ?? SecureSessionService.deleteSecret,
       _userId = userId ?? _signedInUserId,
       _now = now ?? DateTime.now;

  /// Copies untouched for this long are dropped, so member data does not stay on the phone forever.
  static const maxAge = Duration(days: 30);

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  final Future<void> Function(String key) _delete;
  final Future<String> Function() _userId;
  final DateTime Function() _now;

  // Shared by all instances: a save still running when a form closes must finish
  // before the next form (a new controller) reads or clears.
  static Future<void> _queue = Future<void>.value();

  static Future<String> _signedInUserId() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('userId') ?? '';
    if (saved.isNotEmpty) return saved;
    final claims = SecureSessionService.decodeJwtPayload(
      prefs.getString(SecureSessionService.accessTokenKey) ?? '',
    );
    return claims?['userId']?.toString() ?? '';
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<String> _key() async {
    final id = await _userId();
    if (id.isEmpty) throw StateError('No signed-in user for the local draft');
    return 'enrollmentLocalDrafts:$id';
  }

  Future<Map<String, dynamic>> _readAll(String key) async {
    final raw = await _read(key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final all = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final cutoff = _now().subtract(maxAge);
      all.removeWhere((_, entry) {
        final savedAt = entry is Map
            ? DateTime.tryParse('${entry['savedAt']}')
            : null;
        return savedAt == null ||
            savedAt.isBefore(cutoff) ||
            entry['body'] is! Map;
      });
      return all;
    } on Object {
      return {}; // unreadable content: start again
    }
  }

  Future<void> save(String mobile, Map<String, dynamic> body) =>
      _serial(() async {
        final key = await _key();
        final all = await _readAll(key);
        all[mobile] = {'savedAt': _now().toIso8601String(), 'body': body};
        await _write(key, jsonEncode(all));
      });

  Future<EnrollmentLocalDraft?> load(String mobile) => _serial(() async {
    final entry = (await _readAll(await _key()))[mobile];
    if (entry == null) return null;
    return EnrollmentLocalDraft(
      savedAt: DateTime.parse(entry['savedAt'] as String),
      body: Map<String, dynamic>.from(entry['body'] as Map),
    );
  });

  Future<void> remove(String mobile) => _serial(() async {
    final key = await _key();
    final all = await _readAll(key);
    all.remove(mobile);
    if (all.isEmpty) {
      await _delete(key);
    } else {
      await _write(key, jsonEncode(all));
    }
  });
}
