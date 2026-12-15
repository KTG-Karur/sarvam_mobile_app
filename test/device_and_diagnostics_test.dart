import 'package:flutter_test/flutter_test.dart';
import 'package:sarvam/services/device_identity.dart';
import 'package:sarvam/services/device_session.dart';
import 'package:sarvam/services/tracking_diagnostics.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('phone id', () {
    test('is unique to the phone and carries the old build id', () {
      final ids = DeviceIdentity.compose(prefix: 'aid', uniqueId: '9f2c', legacyId: 'TP1A.220624.014');
      expect(ids.deviceId, 'aid:9f2c');
      expect(ids.legacyDeviceId, 'TP1A.220624.014');
      expect(DeviceIdentity.isUnique(ids.deviceId), isTrue);
    });

    test('falls back to the old id, which is not sent as unique', () {
      final ids = DeviceIdentity.compose(prefix: 'aid', uniqueId: ' ', legacyId: 'TP1A.220624.014');
      expect(ids.deviceId, 'TP1A.220624.014');
      expect(ids.legacyDeviceId, isNull);
      expect(DeviceIdentity.isUnique(ids.deviceId), isFalse);
      expect(DeviceIdentity.compose(prefix: 'aid').deviceId, 'unknown_device');
    });

    test('goes with tracking uploads only when it is unique', () async {
      SharedPreferences.setMockInitialValues({DeviceIdentity.prefsKey: 'aid:9f2c'});
      var prefs = await SharedPreferences.getInstance();
      expect(DeviceIdentity.trackingHeaders(prefs, 't'), {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer t',
        'x-device-id': 'aid:9f2c',
      });
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      expect(DeviceIdentity.trackingHeaders(prefs, 't').containsKey('x-device-id'), isFalse);
    });
  });

  group('remembering that the phone was removed', () {
    test('applies to the session that was refused', () async {
      SharedPreferences.setMockInitialValues({'accessToken': 'old'});
      expect(await DeviceSession.pending(), isNull);
      await DeviceSession.markRemoved('Removed.');
      expect(await DeviceSession.pending(), 'Removed.');
    });

    test('never signs out a later sign-in', () async {
      SharedPreferences.setMockInitialValues({'accessToken': 'old'});
      await DeviceSession.markRemoved('Removed.');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('accessToken', 'new');
      expect(await DeviceSession.pending(), isNull);
      await prefs.remove('accessToken');
      expect(await DeviceSession.pending(), isNull);
    });

    test('can be cleared', () async {
      SharedPreferences.setMockInitialValues({'accessToken': 'old'});
      await DeviceSession.markRemoved('Removed.');
      await DeviceSession.clear();
      expect(await DeviceSession.pending(), isNull);
    });
  });

  group('phone events', () {
    test('are recorded when a condition changes, not on every check', () {
      String? change(bool? previous, bool isBad) => TrackingDiagnostics.changeEvent(
        previous: previous,
        isBad: isBad,
        badType: 'PERMISSION_LOST',
        goodType: 'PERMISSION_RESTORED',
      );
      expect(change(null, false), isNull);
      expect(change(null, true), 'PERMISSION_LOST');
      expect(change(false, true), 'PERMISSION_LOST');
      expect(change(true, true), isNull);
      expect(change(true, false), 'PERMISSION_RESTORED');
      expect(change(false, false), isNull);
    });

    test('are sent in the shape the server takes', () {
      final event = TrackingDiagnostics.event(
        'POINTS_REJECTED',
        DateTime.utc(2026, 12, 5, 4, 30),
        'id-1',
        'x' * 400,
      );
      expect(event['occurredAt'], '2026-12-05T04:30:00.000Z');
      expect(event['clientEventId'], 'id-1');
      expect((event['detail'] as String).length, 300);
      expect(
        TrackingDiagnostics.event('SERVICE_STARTED', DateTime.utc(2026), 'id-2').containsKey('detail'),
        isFalse,
      );
    });
  });
}
