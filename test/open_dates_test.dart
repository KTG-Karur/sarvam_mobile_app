import 'package:flutter_test/flutter_test.dart';
import 'package:sarvam/services/open_dates.dart';

void main() {
  final now = DateTime(2026, 12, 5, 11);
  final dates = OpenDates.fromJson({'todayYmd': '2026-12-05', 'fromYmd': '2026-11-26', 'tillYmd': '2026-12-02'}, now)!;

  test('past days are open from the payroll end up to the last EOD', () {
    expect(dates.isOpenPast(DateTime(2026, 11, 25)), isFalse);
    expect(dates.isOpenPast(DateTime(2026, 11, 26)), isTrue);
    expect(dates.isOpenPast(DateTime(2026, 12, 2)), isTrue);
    expect(dates.isOpenPast(DateTime(2026, 12, 3)), isFalse);
    expect(dates.isOpenPast(DateTime(2026, 12, 5)), isFalse);
  });

  test('a closed day says why', () {
    String f(DateTime d) => '${d.day}/${d.month}';
    expect(dates.closedReason(DateTime(2026, 11, 20), f), contains('Payroll is already processed up to 25/11'));
    expect(dates.closedReason(DateTime(2026, 12, 3), f), contains('EOD is not completed for 3/12'));
    expect(dates.closedReason(DateTime(2026, 12, 1), f), isNull);
    expect(dates.closedReason(DateTime(2026, 12, 9), f), isNull);
  });

  test('leave waits only for payroll, not for EOD', () {
    expect(dates.isOpenForLeave(DateTime(2026, 12, 5)), isTrue);
    expect(dates.isOpenForLeave(DateTime(2027, 1, 20)), isTrue);
    expect(dates.isOpenForLeave(DateTime(2026, 12, 4)), isTrue);
    expect(dates.isOpenForLeave(DateTime(2026, 11, 26)), isTrue);
    expect(dates.isOpenForLeave(DateTime(2026, 11, 25)), isFalse);
    String f(DateTime d) => '${d.day}/${d.month}';
    expect(dates.leaveClosedReason(DateTime(2026, 12, 4), f), isNull);
    expect(dates.leaveClosedReason(DateTime(2026, 11, 25), f), contains('Payroll'));
  });

  test('without a processed payroll there is no days-back limit', () {
    final open = OpenDates.fromJson({'todayYmd': '2026-12-05', 'fromYmd': null, 'tillYmd': '2026-12-04'}, now)!;
    expect(open.isOpenPast(DateTime(2026, 3, 1)), isTrue);
  });

  test('nothing is open when payroll covers the last EOD', () {
    final none = OpenDates.fromJson({'todayYmd': '2026-12-05', 'fromYmd': '2026-12-04', 'tillYmd': '2026-12-02'}, now)!;
    expect(none.anyPastDay, isFalse);
    expect(none.isOpenPast(DateTime(2026, 12, 2)), isFalse);
  });

  test('an older server still limits by days back', () {
    final old = OpenDates.fromJson({'maxBackdateDays': 7}, now)!;
    expect(old.from, DateTime(2026, 11, 28));
    expect(old.till, DateTime(2026, 12, 4));
    expect(OpenDates.fromJson('x', now), isNull);
  });
}
