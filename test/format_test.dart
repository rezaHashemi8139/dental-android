import 'package:dental_mobile/format/date_text.dart';
import 'package:dental_mobile/format/jalali.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/support.dart';

void main() {
  test('known days convert to the Jalali calendar', () {
    expect(JalaliDate.fromDateTime(DateTime(2025, 3, 21)), const JalaliDate(1404, 1, 1));
    expect(JalaliDate.fromDateTime(DateTime(2026, 12, 19)), const JalaliDate(1405, 9, 28));
    expect(JalaliDate.fromDateTime(DateTime(1979, 2, 11)), const JalaliDate(1357, 11, 22));
  });

  test('1399 is a leap year with a 30 Esfand', () {
    expect(JalaliDate.fromDateTime(DateTime(2021, 3, 20)), const JalaliDate(1399, 12, 30));
    expect(JalaliDate.fromDateTime(DateTime(2021, 3, 21)), const JalaliDate(1400, 1, 1));
  });

  test('every day over 60 years follows the one before it', () {
    var previous = JalaliDate.fromDateTime(DateTime.utc(1990));
    for (var i = 1; i < 60 * 365; i++) {
      final day = JalaliDate.fromDateTime(DateTime.utc(1990, 1, 1 + i));
      final next = [
        JalaliDate(previous.year, previous.month, previous.day + 1),
        if (previous.day >= 29) JalaliDate(previous.year, previous.month + 1, 1),
        if (previous.month == 12 && previous.day >= 29) JalaliDate(previous.year + 1, 1, 1),
      ];
      expect(next, contains(day));
      expect(day.day, lessThanOrEqualTo(day.month <= 6 ? 31 : 30));
      expect(day.month, lessThanOrEqualTo(12));
      previous = day;
    }
  });

  test('a date reads as on the desktop, a time on the 24-hour clock', () {
    final dates = DateText(fa);
    final at = DateTime(2026, 12, 19, 22, 5);
    expect(dates.date(at), '${fa.mobileCalendarWeekday6}، 28 ${fa.mobileCalendarMonth9} 1405');
    expect(dates.time(at), '22:05');
    expect(dates.time(DateTime(2026, 12, 19, 0, 30)), '00:30');
  });
}
