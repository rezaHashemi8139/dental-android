/// A date in the Solar Hijri (Jalali) calendar, the calendar the desktop shows for Persian.
class JalaliDate {
  const JalaliDate(this.year, this.month, this.day);

  /// Converts a Gregorian date (the date part of [date] only).
  factory JalaliDate.fromDateTime(DateTime date) {
    const daysBeforeMonth = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334];
    final gy = date.year;
    final gm = date.month;
    final gy2 = gm > 2 ? gy + 1 : gy;
    var days =
        355666 +
        365 * gy +
        (gy2 + 3) ~/ 4 -
        (gy2 + 99) ~/ 100 +
        (gy2 + 399) ~/ 400 +
        date.day +
        daysBeforeMonth[gm - 1];
    var jy = -1595 + 33 * (days ~/ 12053);
    days %= 12053;
    jy += 4 * (days ~/ 1461);
    days %= 1461;
    if (days > 365) {
      jy += (days - 1) ~/ 365;
      days = (days - 1) % 365;
    }
    if (days < 186) return JalaliDate(jy, 1 + days ~/ 31, 1 + days % 31);
    return JalaliDate(jy, 7 + (days - 186) ~/ 30, 1 + (days - 186) % 30);
  }

  final int year;
  final int month;
  final int day;

  @override
  bool operator ==(Object other) =>
      other is JalaliDate && other.year == year && other.month == month && other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() => '$year/$month/$day';
}
