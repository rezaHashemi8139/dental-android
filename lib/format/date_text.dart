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

  /// When something was written, as short as it can be: the hour today, «دیروز», else the date.
  String shortly(DateTime at, {DateTime? now}) {
    final today = now ?? DateTime.now();
    if (_sameDay(at, today)) return time(at);
    if (_sameDay(at, DateTime(today.year, today.month, today.day - 1))) return l.mobileChatsYesterday;
    final jalali = JalaliDate.fromDateTime(at);
    return jalali.year == JalaliDate.fromDateTime(today).year
        ? l.mobileChatsDayMonth(day: '${jalali.day}', month: _month(jalali.month))
        : _dayMonthYear(jalali);
  }

  /// The hour, with the date when it was not today.
  String moment(DateTime at, {DateTime? now}) => _sameDay(at, now ?? DateTime.now())
      ? time(at)
      : l.dateFormatDateTime(date: _dayMonthYear(JalaliDate.fromDateTime(at)), time: time(at));

  String _dayMonthYear(JalaliDate jalali) =>
      l.dateFormatDayMonthYear(day: '${jalali.day}', month: _month(jalali.month), year: '${jalali.year}');

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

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
