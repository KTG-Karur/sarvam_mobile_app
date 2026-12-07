import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sarvam/services/device_session.dart';
import 'package:sarvam/services/tracking_outbox.dart';
import 'package:sarvam/services/tracking_upload_rules.dart';

void main() {
  const rows = [
    TrackingOutboxRow(id: 1, clientPingId: 'a', payload: '{}'),
    TrackingOutboxRow(id: 2, clientPingId: 'b', payload: '{}'),
    TrackingOutboxRow(id: 3, clientPingId: 'c', payload: '{}'),
  ];
  String batch(List<Map<String, Object?>> results, [Map<String, Object?>? more]) =>
      jsonEncode({
        'success': true,
        'data': {'results': results, ...?more},
      });
  Map<String, Object?> result(int index, String? id, String status, [String? reason]) => {
    'index': index,
    'clientPingId': id,
    'status': status,
    if (reason != null) 'reason': reason,
  };

  group('a fix leaves the queue only when the server answered for it', () {
    test('accepted and duplicate fixes are removed', () {
      final d = decideBatch(
        201,
        batch([result(0, 'a', 'accepted'), result(1, 'b', 'duplicate'), result(2, 'c', 'accepted')]),
        rows,
      );
      expect(d.delete, unorderedEquals([1, 2, 3]));
      expect(d.unanswered, isEmpty);
      expect(d.madeNoProgress, isFalse);
    });

    test('a fix the answer does not mention is kept', () {
      final d = decideBatch(201, batch([result(0, 'a', 'accepted')]), rows);
      expect(d.delete, [1]);
      expect(d.unanswered, [2, 3]);
    });

    test('a success answer without results removes nothing', () {
      for (final body in [
        '<html>Sign in to Wi-Fi</html>',
        '',
        '{"success":true}',
        '{"success":true,"data":{"results":"x"}}',
      ]) {
        final d = decideBatch(200, body, rows);
        expect(d.delete, isEmpty, reason: body);
        expect(d.unanswered, [1, 2, 3]);
        expect(d.madeNoProgress, isTrue);
      }
    });

    test('an answer naming a fix that was not sent removes nothing', () {
      final d = decideBatch(201, batch([result(0, 'zz', 'accepted')]), rows);
      expect(d.delete, isEmpty);
    });

    test('results without ids are matched by position', () {
      final d = decideBatch(201, batch([result(1, null, 'accepted'), result(9, null, 'accepted')]), rows);
      expect(d.delete, [2]);
    });

    test('refused fixes are removed and counted by reason; unstorable ones are retried', () {
      final d = decideBatch(
        201,
        batch([
          result(0, 'a', 'invalid', 'Too old'),
          result(1, 'b', 'invalid', 'Too old'),
          result(2, 'c', 'invalid', 'Could not be stored'),
        ]),
        rows,
      );
      expect(d.delete, unorderedEquals([1, 2]));
      expect(d.couldNotStore, [3]);
      expect(d.rejected, {'Too old': 2});
    });

    test('a batch where nothing could be stored is not re-sent straight away', () {
      final d = decideBatch(
        201,
        batch([for (var i = 0; i < 3; i++) result(i, rows[i].clientPingId, 'invalid', 'Could not be stored')]),
        rows,
      );
      expect(d.madeNoProgress, isTrue);
    });
  });

  group('one phone per account', () {
    const removedBody = '{"success":false,"code":"DEVICE_REMOVED","message":"Removed."}';

    test('a removed phone keeps the fixes the server refused', () {
      final d = decideBatch(401, removedBody, rows);
      expect(d.delete, isEmpty);
      expect(d.unanswered, [1, 2, 3]);
      expect(d.removedMessage, 'Removed.');
    });

    test('fixes captured before removal are handed in, then the phone is removed', () {
      final d = decideBatch(
        201,
        batch([
          result(0, 'a', 'accepted'),
          result(1, 'b', 'invalid', 'Captured after this phone was removed'),
          result(2, 'c', 'invalid', 'Captured after this phone was removed'),
        ], {'deviceRemoved': true}),
        rows,
      );
      expect(d.delete, unorderedEquals([1, 2, 3]));
      expect(d.removedMessage, DeviceSession.defaultMessage);
    });

    test('another phone holding the account also removes this one', () {
      expect(
        DeviceSession.removalMessage(403, {'code': 'DEVICE_NOT_REGISTERED', 'error': 'Other phone'}),
        'Other phone',
      );
    });

    test('other refusals do not sign the phone out', () {
      expect(DeviceSession.removalMessage(401, '{"message":"Invalid token"}'), isNull);
      expect(DeviceSession.removalMessage(403, '{"code":"APP_UPDATE_REQUIRED"}'), isNull);
      expect(DeviceSession.removalMessage(403, '{"code":"DEVICE_REMOVED"}'), isNull);
      expect(DeviceSession.removalMessage(500, removedBody), isNull);
      expect(DeviceSession.removalMessage(401, 'not json'), isNull);
      expect(DeviceSession.removalMessage(null, null), isNull);
    });
  });

  group('single fix upload', () {
    const row = TrackingOutboxRow(id: 7, clientPingId: 'x', payload: '{}');

    test('stored or already stored', () {
      expect(decideSingle(201, '{"success":true,"data":{"id":"1"}}', row).delete, [7]);
      expect(decideSingle(200, '{"success":true,"data":{"duplicate":true}}', row).delete, [7]);
    });

    test('refused for good', () {
      final d = decideSingle(400, '{"success":false,"error":"Too old"}', row);
      expect(d.delete, [7]);
      expect(d.rejected, {'Too old': 1});
    });

    test('kept when the answer is not the server', () {
      for (final (code, body) in [
        (200, '<html></html>'),
        (400, '<html>Bad gateway</html>'),
        (401, '{"message":"expired"}'),
        (503, '{"success":false}'),
        (403, '{"code":"APP_UPDATE_REQUIRED"}'),
      ]) {
        final d = decideSingle(code, body, row);
        expect(d.delete, isEmpty, reason: '$code $body');
        expect(d.unanswered, [7]);
      }
    });

    test('removed phone', () {
      final d = decideSingle(401, '{"code":"DEVICE_REMOVED"}', row);
      expect(d.delete, isEmpty);
      expect(d.removedMessage, DeviceSession.defaultMessage);
    });
  });

  group('failing uploads are reported once', () {
    final start = DateTime(2026, 12, 5, 10);

    test('only after 15 minutes, and recovery only if it was reported', () {
      final health = UploadHealth();
      expect(health.failed(start), isFalse);
      expect(health.failed(start.add(const Duration(minutes: 14))), isFalse);
      expect(health.failed(start.add(const Duration(minutes: 15))), isTrue);
      expect(health.failed(start.add(const Duration(minutes: 40))), isFalse);
      expect(health.succeeded(), isTrue);
      expect(health.succeeded(), isFalse);
    });

    test('a short blip is not news', () {
      final health = UploadHealth();
      health.failed(start);
      expect(health.succeeded(), isFalse);
      expect(health.failed(start.add(const Duration(hours: 1))), isFalse);
    });
  });
}
