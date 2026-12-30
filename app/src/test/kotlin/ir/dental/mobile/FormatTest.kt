package ir.dental.mobile

import ir.dental.mobile.bridge.BridgeFailure
import ir.dental.mobile.format.*
import java.io.File
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

private fun millis(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0) =
    LocalDateTime.of(year, month, day, hour, minute).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()

class FormatTest {
    private val lines = File("src/main/assets/texts").readLines()

    @Before
    fun load() = Texts.load(lines.asSequence())

    @Test
    fun `known days convert to the Jalali calendar`() {
        for ((date, expected) in listOf(
            LocalDate.of(2025, 3, 21) to Jalali(1404, 1, 1),
            LocalDate.of(2026, 12, 19) to Jalali(1405, 9, 28),
            LocalDate.of(1979, 2, 11) to Jalali(1357, 11, 22),
            // 1399 is a leap year.
            LocalDate.of(2021, 3, 20) to Jalali(1399, 12, 30),
            LocalDate.of(2021, 3, 21) to Jalali(1400, 1, 1),
        )) assertEquals(expected, jalali(date))
    }

    @Test
    fun `every day over 60 years follows the one before it`() {
        var day = LocalDate.of(1990, 1, 1)
        var previous = jalali(day)
        repeat(60 * 365) {
            day = day.plusDays(1)
            val now = jalali(day)
            val next = listOf(
                Jalali(previous.year, previous.month, previous.day + 1),
                if (previous.day >= 29) Jalali(previous.year, previous.month + 1, 1) else null,
                if (previous.month == 12 && previous.day >= 29) Jalali(previous.year + 1, 1, 1) else null,
            )
            assertTrue("$now", now in next)
            assertTrue("$now", now.day <= if (now.month <= 6) 31 else 30)
            assertTrue("$now", now.month <= 12)
            previous = now
        }
    }

    @Test
    fun `a date reads as on the desktop, a time on the 24-hour clock`() {
        val at = millis(2026, 12, 19, 22, 5)
        assertEquals("شنبه، 28 آذر 1405", dateText(at))
        assertEquals("22:05", timeText(at))
        assertEquals("00:30", timeText(millis(2026, 12, 19, 0, 30)))
        assertEquals("22:05", shortly(at, now = millis(2026, 12, 19, 23)))
        assertEquals(t("mobile.chats.yesterday"), shortly(at, now = millis(2026, 12, 20, 1)))
        assertEquals("28 آذر", shortly(at, now = millis(2026, 12, 25)))
        assertEquals("28 آذر 1405", shortly(at, now = millis(2027, 5, 1)))
        assertEquals("22:05", moment(at, now = at))
        assertTrue(moment(at, now = millis(2026, 12, 20)).run { "28 آذر 1405" in this && "22:05" in this })
    }

    @Test
    fun `an unknown key from the computer shows the general message, never the key`() {
        assertEquals(t("mobile.errors.unexpected"), textOf(BridgeFailure("something.new", mapOf("a" to "b"))))
        val text = textOf(BridgeFailure("mobile.photos.max", mapOf("number" to "3")))
        assertTrue(text, "3" in text && "{{" !in text)
        assertNull(known("something.new"))
    }

    /** Each key that stands whole in the code has its text. */
    @Test
    fun `the app has every text it asks for`() {
        val keys = lines.map { it.substringBefore('\t') }.toSet()
        val groups = keys.map { it.substringBefore('.') }.toSet()
        val written = Regex("\"([a-z][A-Za-z]*(?:\\.[A-Za-z0-9_]+)+)\"")
        val asked = File("src/main/kotlin").walk().filter { it.isFile }.flatMap { written.findAll(it.readText()) }
            .map { it.groupValues[1] }.filter { it.substringBefore('.') in groups }.toSet()
        assertTrue("${asked.size}", asked.size > 150)
        // Only compared with, never shown.
        val compared = setOf("mobile.errors.notOpen", "mobile.errors.phoneUnknown", "update.errors.required")
        assertEquals(emptyList<String>(), (asked - keys - compared).sorted())
    }
}
