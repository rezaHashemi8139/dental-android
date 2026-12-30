// Dates and times as the desktop shows them for Persian: Jalali calendar, 24-hour clock. Digits stay 0-9 here; the app font
// (Vazirmatn FD) draws them as Persian digits.
package ir.dental.mobile.format

import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId

/** A date in the Solar Hijri (Jalali) calendar. */
data class Jalali(val year: Int, val month: Int, val day: Int)

private val daysBeforeMonth = intArrayOf(0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334)

fun jalali(date: LocalDate): Jalali {
    val gregorian = date.year
    val leap = if (date.monthValue > 2) gregorian + 1 else gregorian
    var days = 355666 + 365 * gregorian + (leap + 3) / 4 - (leap + 99) / 100 + (leap + 399) / 400 +
        date.dayOfMonth + daysBeforeMonth[date.monthValue - 1]
    var year = -1595 + 33 * (days / 12053)
    days %= 12053
    year += 4 * (days / 1461)
    days %= 1461
    if (days > 365) {
        year += (days - 1) / 365
        days = (days - 1) % 365
    }
    return if (days < 186) Jalali(year, 1 + days / 31, 1 + days % 31) else Jalali(year, 7 + (days - 186) / 30, 1 + (days - 186) % 30)
}

/** The phone's own time at [millis]. */
fun local(millis: Long): LocalDateTime = LocalDateTime.ofInstant(Instant.ofEpochMilli(millis), ZoneId.systemDefault())

/** «شنبه، ۲۸ آذر ۱۴۰۵». */
fun dateText(date: LocalDate): String =
    t("dateFormat.weekdayDayMonthYear", "weekday" to t("mobile.calendar.weekday${date.dayOfWeek.value}"), *parts(jalali(date)))

fun dateText(millis: Long) = dateText(local(millis).toLocalDate())

/** When something was written, as short as it can be: the hour today, «دیروز», else the date. */
fun shortly(millis: Long, now: Long = System.currentTimeMillis()): String {
    val date = local(millis).toLocalDate()
    val today = local(now).toLocalDate()
    val jalali = jalali(date)
    return when {
        date == today -> timeText(millis)
        date == today.minusDays(1) -> t("mobile.chats.yesterday")
        jalali.year == jalali(today).year -> t("mobile.chats.dayMonth", *parts(jalali))
        else -> dayMonthYear(jalali)
    }
}

/** The hour, with the date when it was not today. */
fun moment(millis: Long, now: Long = System.currentTimeMillis()): String {
    val date = local(millis).toLocalDate()
    if (date == local(now).toLocalDate()) return timeText(millis)
    return t("dateFormat.dateTime", "date" to dayMonthYear(jalali(date)), "time" to timeText(millis))
}

private fun dayMonthYear(date: Jalali) = t("dateFormat.dayMonthYear", *parts(date))

private fun parts(date: Jalali): Array<Pair<String, Any>> =
    arrayOf("day" to date.day, "month" to t("mobile.calendar.month${date.month}"), "year" to date.year)

/** «10:00». */
fun timeText(millis: Long): String = local(millis).run { "${two(hour)}:${two(minute)}" }

fun two(value: Int) = value.toString().padStart(2, '0')
