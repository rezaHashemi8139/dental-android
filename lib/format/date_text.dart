import '../l10n/generated/app_localizations.dart';
import 'jalali.dart';

/// Dates and times as the desktop shows them for Persian: Jalali calendar, 24-hour clock. Digits stay
/// 0-9 here; the app font (Vazirmatn FD) draws them as Persian digits.
class DateText {
  const DateText(this.l);

  final AppLocalizations l;

  /// «شنبه، ۲۸ آذر ۱۴۰۵».
  String date(DateTime at) {
    final jalali = JalaliDate.fromDateTime(at);
    return l.dateFormatWeekdayDayMonthYear(
      weekday: _weekday(at.weekday),
      day: '${jalali.day}',
      month: _month(jalali.month),
      year: '${jalali.year}',
    );
  }

  /// «10:00».
  String time(DateTime at) => '${_two(at.hour)}:${_two(at.minute)}';

  static String _two(int value) => value.toString().padLeft(2, '0');

  String _month(int month) => switch (month) {
    1 => l.mobileCalendarMonth1,
    2 => l.mobileCalendarMonth2,
    3 => l.mobileCalendarMonth3,
    4 => l.mobileCalendarMonth4,
    5 => l.mobileCalendarMonth5,
    6 => l.mobileCalendarMonth6,
    7 => l.mobileCalendarMonth7,
    8 => l.mobileCalendarMonth8,
    9 => l.mobileCalendarMonth9,
    10 => l.mobileCalendarMonth10,
    11 => l.mobileCalendarMonth11,
    _ => l.mobileCalendarMonth12,
  };

  String _weekday(int weekday) => switch (weekday) {
    DateTime.monday => l.mobileCalendarWeekday1,
    DateTime.tuesday => l.mobileCalendarWeekday2,
    DateTime.wednesday => l.mobileCalendarWeekday3,
    DateTime.thursday => l.mobileCalendarWeekday4,
    DateTime.friday => l.mobileCalendarWeekday5,
    DateTime.saturday => l.mobileCalendarWeekday6,
    _ => l.mobileCalendarWeekday7,
  };
}
