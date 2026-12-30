package ir.dental.mobile.host

import ir.dental.mobile.async.delay
import ir.dental.mobile.async.inBackground
import ir.dental.mobile.bridge.*
import ir.dental.mobile.link.*
import ir.dental.mobile.support.*
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread
import org.junit.Assume.assumeTrue

// The desktop's real bridge, assistant and database, with invented people (dental-desktop src-tauri/src/phone_test_host.rs).
// README.md says how to start it; without its control port the tests of this package are skipped.

private val control = System.getenv("DENTAL_PHONE_TEST_CONTROL")?.toIntOrNull()

/** `phone_bridge::tests::PASSWORD` of the desktop. */
const val PASSWORD = "Passw0rd-user10"

fun hostTest(limit: Long = 60_000, work: suspend Cleanup.() -> Unit) {
    assumeTrue("needs the desktop's phone_test_host (README.md)", control != null)
    test(limit, work)
}

/** The network of the host: its server key is the tests' own, and it listens on loopback only. */
fun hostComputers(phone: MemoryKeys = MemoryKeys(), key: ByteArray = testServerKey) =
    Computers(KnownComputers(phone), key = key, mayOpen = { InetAddress.getByAddress(it).isLoopbackAddress })

private suspend fun answerTo(command: String): String = inBackground {
    Socket("127.0.0.1", control!!).use {
        it.getOutputStream().write("$command\n".toByteArray())
        it.getInputStream().bufferedReader().readLine().trimEnd()
    }
}

/** Waits until [test] gives something. */
suspend fun <T : Any> eventually(what: String, millis: Long = 15_000, test: suspend () -> T?): T {
    val started = ticks()
    while (true) {
        test()?.let { return it }
        if (ticks() - started > millis) throw AssertionError("not yet: $what")
        delay(20)
    }
}

/** A computer of its own for a test: each limits how often codes are asked for. The host plays the colleague at it. */
class HostComputer private constructor(port: Int, val id: String) {
    val at = Address("127.0.0.1", port)

    suspend fun tell(command: String, value: Any? = null): String = answerTo("$command ${at.port}" + (value?.let { " $it" } ?: ""))

    suspend fun code() = tell("code")

    /** The computer notices a closed link within a second or so. */
    suspend fun screenCloses() = eventually("the code closes", 5000) { if (code().isEmpty()) true else null }

    companion object {
        suspend fun start(): HostComputer {
            val port = answerTo("new").toInt()
            val found = hostComputers().askAll(listOf(Address("127.0.0.1", port)))
            val id = found.computers.single().certificate.fingerprint
            found.close()
            return HostComputer(port, id)
        }
    }
}

/** The network between the phone and a computer: it can be cut, and mended. */
class Network(cleanup: Cleanup, to: HostComputer) {
    private val server = loopbackServer()
    private val links = CopyOnWriteArrayList<Socket>()

    @Volatile
    private var down = false
    val at get() = server.at

    init {
        cleanup.after {
            server.close()
            cut()
        }
        thread(isDaemon = true) {
            try {
                while (true) {
                    val phone = server.accept()
                    if (down) {
                        phone.close()
                        continue
                    }
                    val computer = Socket(to.at.host, to.at.port)
                    links += listOf(phone, computer)
                    for ((from, into) in listOf(phone to computer, computer to phone)) thread(isDaemon = true) {
                        try {
                            from.getInputStream().copyTo(into.getOutputStream())
                            into.shutdownOutput()
                        } catch (_: Exception) {
                            into.close()
                        }
                    }
                }
            } catch (_: Exception) {
            }
        }
    }

    fun cut() {
        down = true
        links.forEach(Socket::close)
        links.clear()
    }

    fun mend() {
        down = false
    }
}

/** A session in the app's way, with what its screens would get. */
class HostSession private constructor(loggedIn: LoggedIn, clock: () -> Long) {
    val events = ArrayList<SessionEvent>()
    val session: PhoneSession

    init {
        val computers = hostComputers()
        val fingerprint = loggedIn.computer.certificate.fingerprint
        session = PhoneSession(loggedIn, clock, reach = { computers.reach(it, fingerprint) }, onLink = {}, onEnd = {})
        session.session.events.listen(events::add)
    }

    /** The assistant's events since the conversation was opened. */
    val shown: List<AssistantEvent>
        get() {
            val opened = events.indexOfLast { it is ConversationOpened }
            val live = (events.getOrNull(opened) as? ConversationOpened)?.conversation?.live.orEmpty()
            return live + events.drop(opened + 1).filterIsInstance<AssistantUpdate>().map { it.event }
        }

    val cards get() = shown.filterIsInstance<CardEvent>().map { it.card }

    /** The button of the last booking card. */
    val bookingToken get() = cards.filterIsInstance<ConfirmCard>().last { it.action == CardAction.CREATE }.token

    suspend fun ask(vararg frame: Pair<String, Any?>) = session.request(Json(*frame))

    suspend fun send(text: String) = ask("type" to "send", "text" to text, "timeZone" to "")

    suspend fun decide(token: String, confirm: Boolean) = ask("type" to "decide", "token" to token, "confirm" to confirm)

    /** Waits for an event among those from [from] on. */
    suspend inline fun <reified T : SessionEvent> until(from: Int = 0, crossinline test: (T) -> Boolean = { true }): T =
        eventually(T::class.simpleName!!) { events.drop(from).filterIsInstance<T>().firstOrNull { test(it) } }

    suspend fun link(down: Boolean, from: Int = 0) = until<LinkChanged>(from) { it.reconnecting == down }

    companion object {
        suspend fun login(cleanup: Cleanup, at: Address, username: String = "user10", clock: () -> Long = ::ticks) =
            start(cleanup, hostComputers().login(listOf(at), username, PASSWORD), clock)

        fun start(cleanup: Cleanup, loggedIn: LoggedIn, clock: () -> Long = ::ticks) =
            HostSession(loggedIn, clock).also { cleanup.after { it.session.disconnect() } }
    }
}
