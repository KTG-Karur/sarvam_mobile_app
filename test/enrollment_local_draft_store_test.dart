import 'package:flutter_test/flutter_test.dart';
import 'package:sarvam/services/enrollment_local_draft_store.dart';

void main() {
  late Map<String, String> storage;
  late String user;
  late DateTime now;

  EnrollmentLocalDraftStore store() => EnrollmentLocalDraftStore(
    read: (key) async => storage[key],
    write: (key, value) async {
      await Future<void>.delayed(const Duration(milliseconds: 1));
      storage[key] = value;
    },
    delete: (key) async => storage.remove(key),
    userId: () async => user,
    now: () => now,
  );

  setUp(() {
    storage = {};
    user = 'fdo-1';
    now = DateTime(2026, 12, 30, 10);
  });

  test('keeps a separate copy per mobile number', () async {
    await store().save('9000000001', {'firstName': 'A'});
    await store().save('9000000002', {'firstName': 'B'});
    expect((await store().load('9000000001'))!.body['firstName'], 'A');
    expect((await store().load('9000000002'))!.body['firstName'], 'B');
    expect(await store().load('9000000003'), isNull);
  });

  test('another user on the same phone cannot see it', () async {
    await store().save('9000000001', {'firstName': 'A'});
    user = 'fdo-2';
    expect(await store().load('9000000001'), isNull);
  });

  test('remove clears only that member and leaves nothing behind', () async {
    await store().save('9000000001', {'firstName': 'A'});
    await store().save('9000000002', {'firstName': 'B'});
    await store().remove('9000000001');
    expect(await store().load('9000000001'), isNull);
    expect(await store().load('9000000002'), isNotNull);
    await store().remove('9000000002');
    expect(storage, isEmpty);
  });

  test('a save still running cannot bring back a removed copy', () async {
    final saving = store().save('9000000001', {'firstName': 'A'});
    final removing = store().remove('9000000001');
    await Future.wait([saving, removing]);
    expect(await store().load('9000000001'), isNull);
  });

  test('drops copies older than 30 days', () async {
    await store().save('9000000001', {'firstName': 'A'});
    now = now.add(const Duration(days: 31));
    expect(await store().load('9000000001'), isNull);
  });

  test('unreadable storage does not block saving', () async {
    storage['enrollmentLocalDrafts:fdo-1'] = 'not json';
    expect(await store().load('9000000001'), isNull);
    await store().save('9000000001', {'firstName': 'A'});
    expect(await store().load('9000000001'), isNotNull);
  });

  test('fails when nobody is signed in, and the next call still works', () async {
    user = '';
    await expectLater(store().save('9000000001', {}), throwsStateError);
    user = 'fdo-1';
    await store().save('9000000001', {'firstName': 'A'});
    expect(await store().load('9000000001'), isNotNull);
  });
}
