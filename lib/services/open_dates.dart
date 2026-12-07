/// The PAST days still open for attendance regularization and back-dated leave,
/// starting the day after the last processed payroll. Regularization ends at the
/// last day whose EOD is done; leave does not wait for EOD.
/// Sent by GET /api/hr/regularization/config; the server enforces it.
class OpenDates {
  const OpenDates({required this.today, required this.till, this.from});

  final DateTime today;

  /// Earliest open past day; null when no payroll closes anything yet.
  final DateTime? from;

  /// Latest open past day.
  final DateTime till;

  static DateTime dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

  /// An older server only says how many days back are allowed.
  static OpenDates? fromJson(Object? json, DateTime now) {
    if (json is! Map) return null;
    DateTime? day(String key) {
      final parsed = DateTime.tryParse(json[key]?.toString() ?? '');
      return parsed == null ? null : dayOf(parsed);
    }

    final today = day('todayYmd') ?? dayOf(now);
    final till = day('tillYmd');
    if (till != null) {
      return OpenDates(today: today, from: day('fromYmd'), till: till);
    }
    final days = json['maxBackdateDays'];
    if (days is! num || days <= 0) return null;
    return OpenDates(
      today: today,
      from: DateTime(today.year, today.month, today.day - days.toInt()),
      till: DateTime(today.year, today.month, today.day - 1),
    );
  }

  /// The first day a date picker needs to show.
  DateTime get earliest => from ?? DateTime(today.year - 1, today.month, today.day);

  bool get anyPastDay => !till.isBefore(earliest);

  bool isOpenPast(DateTime day) {
    final d = dayOf(day);
    return d.isBefore(today) && !d.isBefore(earliest) && !d.isAfter(till);
  }

  /// Leave: only the processed payroll closes a past day; EOD does not.
  /// Today and future dates are always open.
  bool isOpenForLeave(DateTime day) {
    final d = dayOf(day);
    return !d.isBefore(today) || !d.isBefore(earliest);
  }

  /// Why a day is closed for leave; null when it can be picked.
  String? leaveClosedReason(DateTime day, String Function(DateTime) format) =>
      isOpenForLeave(day) ? null : closedReason(day, format);

  /// Why a past day is closed, in the web's words; null when it can be picked.
  String? closedReason(DateTime day, String Function(DateTime) format) {
    final d = dayOf(day);
    if (!d.isBefore(today) || isOpenPast(d)) return null;
    final start = from;
    if (start != null && d.isBefore(start)) {
      final paidTill = DateTime(start.year, start.month, start.day - 1);
      return 'Payroll is already processed up to ${format(paidTill)}. Only dates from ${format(start)} are open.';
    }
    if (d.isAfter(till)) {
      return 'EOD is not completed for ${format(d)}. Past dates are open only up to ${format(till)}.';
    }
    return '${format(d)} is not open.';
  }

  /// What the regularization screen tells the employee.
  String describe(String Function(DateTime) format) {
    if (!anyPastDay) return 'No past date is open right now (payroll already covers the last EOD date).';
    final start = from == null ? 'any earlier day' : '${format(from!)} (after the processed payroll)';
    return 'Open dates: $start to ${format(till)} (last EOD).';
  }
}
