package ir.dental.mobile.update

import ir.dental.mobile.async.Promise
import ir.dental.mobile.support.*
import java.io.IOException
import org.junit.Assert.*
import org.junit.Test

private const val MINUTE = 60_000L

class UpdatesTest {
    private var now = 0L
    private val updater = FakeUpdater()
    private val updates = Updates(updater) { now }

    private suspend fun comesBack(after: Long = 0) {
        updates.onHidden()
        now += after
        updates.onVisible()
        settle()
    }

    private suspend fun finds(version: NewVersion?) {
        updater.found = done(version)
        comesBack(61 * MINUTE)
    }

    @Test
    fun `it asks the server at the start, then once an hour, and sooner after a failure`() = test {
        updates.onVisible()
        settle()
        assertEquals(1, updater.checks)
        comesBack(after = 59 * MINUTE)
        assertEquals(1, updater.checks)
        updater.found = failed(IOException())
        comesBack(after = 2 * MINUTE)
        assertEquals(2, updater.checks)
        comesBack(after = 6 * MINUTE)
        assertEquals(3, updater.checks)
    }

    @Test
    fun `it asks nothing without a server`() = test {
        val none = Updates(null) { now }
        none.onVisible()
        settle()
        assertNull(none.available)
    }

    @Test
    fun `an optional version is offered once, and again when there is a newer one`() = test {
        finds(newVersion("1.1.0"))
        assertTrue(updates.waitsToAsk)
        assertFalse(updates.required)
        updates.ask()
        assertTrue(updates.asking)
        updates.later()
        assertFalse(updates.asking || updates.waitsToAsk)
        finds(newVersion("1.1.0"))
        assertFalse(updates.waitsToAsk)
        finds(newVersion("1.2.0"))
        assertTrue(updates.waitsToAsk)
    }

    @Test
    fun `a required version closes the question, and only the server lifts it`() = test {
        finds(newVersion("1.1.0"))
        updates.ask()
        finds(newVersion("1.1.0", required = true))
        assertTrue(updates.required)
        assertFalse(updates.asking || updates.waitsToAsk)

        updater.found = failed(IOException())
        comesBack()
        assertTrue(updates.required)

        // Asked each time the app comes back, not once an hour.
        updater.found = done(null)
        comesBack()
        assertFalse(updates.required)
    }

    @Test
    fun `an installation shows how far it is and cannot be put off or started twice`() = test {
        finds(newVersion("1.1.0"))
        updates.ask()
        updates.install()
        updates.install()
        updater.progress(0.5)
        assertEquals(listOf("1.1.0"), updater.installed)
        assertEquals(50, updates.percent)
        updates.later()
        assertTrue(updates.asking && updates.installing)
    }

    @Test
    fun `a failed installation says why and can be tried again`() = test {
        finds(newVersion("1.1.0", required = true))
        for ((error, failure) in listOf(IOException() to Updates.Failure.DOWNLOAD, NotInstalled() to Updates.Failure.INSTALL)) {
            updater.installation = failed(error)
            updates.install()
            settle()
            assertFalse(updates.installing)
            assertEquals(failure, updates.failure)
        }
        // Refused in Android's own question: nothing went wrong, and it is still required.
        updater.installation = done(Unit)
        updates.install()
        settle()
        assertNull(updates.failure)
        assertTrue(updates.required)
    }

    @Test
    fun `a check that ends during an installation changes nothing`() = test {
        finds(newVersion("1.1.0"))
        val answer = Promise<NewVersion?>()
        updater.found = answer
        comesBack(61 * MINUTE)
        updates.install()
        answer.complete(null)
        settle()
        assertEquals("1.1.0", updates.available?.name)
    }
}
