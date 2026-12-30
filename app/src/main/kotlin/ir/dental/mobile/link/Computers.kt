// The computers on the clinic network: which addresses may be opened (MC-12), what each one answers, and logging in with
// the password (FR-2..FR-9). A computer counts only after the whole handshake (MC-6).
package ir.dental.mobile.link

import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.async
import ir.dental.mobile.async.inBackground
import ir.dental.mobile.async.launch
import ir.dental.mobile.bridge.OtherVersion
import ir.dental.mobile.bridge.RefusalReason
import ir.dental.mobile.bridge.Refused
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

private const val MAX_COMPUTERS = 32

/** Handshakes at the same time, at most. */
private const val AT_ONCE = 4
private const val CONNECT_TIME = 3000
private const val HANDSHAKE_TIME = 5000L

/** The computer checks one password at a time and holds back wrong answers for a second each. */
private const val LOGIN_TIME = 30_000L

/** Where a computer listens: an IPv4 address. */
data class Address(val host: String, val port: Int)

/** A verified computer with a colleague logged in and unlocked, on an open link. */
class OpenComputer(val address: Address, answer: Open) {
    val certificate = answer.certificate
    val link = answer.link
    val hostname = answer.hostname

    /** Whether the colleague's role may use the phone. */
    val mobileAllowed = answer.mobileAllowed
}

/** What the network answered. Whoever asked closes the links. */
class Found {
    val computers = ArrayList<OpenComputer>()
    var noAccount = false
    var otherVersion: OtherVersion? = null

    fun close() = computers.forEach { it.link.destroy() }
}

/** What became of the computer a phone knows by its key. */
sealed class Reached

class ReachedOpen(val computer: OpenComputer) : Reached()

/** The first address answers, but its account there is closed, or it is another computer or version by now. */
object ReachedOther : Reached()

object ReachedNobody : Reached()

/** A logged-in link, and the computer's `connected` frame. */
class LoggedIn(val computer: OpenComputer, val connected: Json)

class RefusedLogin(val refused: Refused) : Exception(refused.reason.name)

/** The four numbers of the IPv4 address [host]; null when it is anything else. */
fun ipv4(host: String): ByteArray? {
    val parts = host.split('.')
    if (parts.size != 4) return null
    return ByteArray(4) {
        val part = parts[it]
        if (part.length !in 1..3 || !part.all { digit -> digit in '0'..'9' } || part.toInt() > 255) return null
        part.toInt().toByte()
    }
}

/** IPv4 of a private or link-local network, which is all the desktop listens on. */
fun isLocal(ip: ByteArray): Boolean {
    val second = ip[1].toInt() and 0xff
    return when (ip[0].toInt() and 0xff) {
        10 -> true
        192 -> second == 168
        169 -> second == 254
        172 -> second in 16..31
        else -> false
    }
}

/** The other arguments are for the tests, whose computers have their own server key and listen on loopback. */
class Computers(
    /** Those that may be asked for a QR code. */
    val known: KnownComputers,
    private val key: ByteArray = serverKey(),
    private val mayOpen: (ip: ByteArray) -> Boolean = ::isLocal,
    /** Unix seconds, for the certificate's expiry. */
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
) {
    /** The usable addresses of [found] ("192.168.1.5:47616"), once each. Anything else is dropped. */
    fun usable(found: List<String>): List<Address> = found.mapNotNull { text ->
        val host = text.substringBefore(':')
        val port = text.substringAfter(':', "").takeIf { it.length <= 5 && it.all { digit -> digit in '0'..'9' } }?.toIntOrNull()
        val ip = ipv4(host)
        if (ip != null && port != null && port in 1..0xffff && mayOpen(ip)) Address(host, port) else null
    }.distinct().take(MAX_COMPUTERS)

    /** One that does not answer, or cannot prove its key, gives null. */
    private fun ask(address: Address): Promise<Answer?> = async {
        val time = now()
        inBackground {
            val socket = Socket()
            try {
                socket.connect(InetSocketAddress(InetAddress.getByAddress(ipv4(address.host)), address.port), CONNECT_TIME)
                socket.tcpNoDelay = true
                connect(socket, key, time, HANDSHAKE_TIME)
            } catch (_: Exception) {
                socket.close()
                null
            }
        }
    }

    /** Asks every computer. */
    suspend fun askAll(addresses: List<Address>): Found {
        val found = Found()
        for (group in addresses.chunked(AT_ONCE)) {
            group.map(::ask).forEachIndexed { index, asked ->
                when (val answer = asked.await()) {
                    null -> {}
                    is Open -> found.computers += OpenComputer(group[index], answer)
                    is NoAccount -> found.noAccount = true
                    is OtherBridgeVersion -> {
                        val side = if (answer.version < BRIDGE_VERSION) OtherVersion.COMPUTER_OLDER else OtherVersion.PHONE_OLDER
                        val earlier = found.otherVersion
                        found.otherVersion = if (earlier == null || earlier == side) side else OtherVersion.UNCLEAR
                    }
                }
            }
        }
        return found
    }

    /**
     * Looks for the computer whose certificate key has [fingerprint], on a new link (MC-3); the first address is where it was
     * last. It does not wait for the others.
     */
    suspend fun reach(addresses: List<Address>, fingerprint: String): Reached {
        var reached: Reached = ReachedNobody
        for (group in addresses.chunked(AT_ONCE)) {
            val match = Promise<OpenComputer?>()
            var left = group.size
            for (address in group) launch {
                val answer = ask(address).await()
                if (answer is Open && !match.isDone && answer.certificate.fingerprint == fingerprint) {
                    match.complete(OpenComputer(address, answer))
                } else {
                    if (answer is Open) answer.link.destroy()
                    if (answer != null && address == addresses.first()) reached = ReachedOther
                }
                if (--left == 0) match.complete(null)
            }
            match.await()?.let { return ReachedOpen(it) }
        }
        return reached
    }

    /**
     * Method a: the password goes only to the computer whose certificate names this account; with two, to the one that logged in
     * last (FR-5). It answers with the key this phone asks for a QR code with from now on, in place of the one it has. Throws
     * [RefusedLogin].
     */
    suspend fun login(addresses: List<Address>, username: String, password: String): LoggedIn {
        val found = askAll(addresses)
        var chosen: OpenComputer? = null
        for (computer in found.computers) {
            val certificate = computer.certificate
            if (!certificate.mayGetPasswordOf(username, now())) continue
            if (certificate.isDemo && password != DEMO_PASSWORD) continue
            if (chosen == null || certificate.issuedAt >= chosen.certificate.issuedAt) chosen = computer
        }
        // The other links close before the password is sent.
        for (computer in found.computers) if (computer !== chosen) computer.link.destroy()
        if (chosen == null) throw RefusedLogin(nobody(found))
        val (certificate, link) = chosen.certificate to chosen.link
        var loggedIn = false
        try {
            val phone = known.phone()
            link.send(
                Json(
                    "type" to "login",
                    // Exactly the username the server signed.
                    "username" to certificate.username,
                    "password" to password,
                    "device" to phone["model"],
                    "phone" to phone,
                    "key" to known.keyFor(certificate),
                ),
            )
            val answer = link.receive(LOGIN_TIME)
            if (answer["type"] != "connected") throw RefusedLogin(refusal(answer))
            (answer["phoneKey"] as? String)?.takeIf(::isPhoneKey)?.let { known.remember(certificate, it) }
            loggedIn = true
            return LoggedIn(chosen, answer)
        } catch (_: LinkError) {
            throw RefusedLogin(Refused(RefusalReason.FAILED))
        } finally {
            if (!loggedIn) link.destroy()
        }
    }

    private fun nobody(found: Found): Refused {
        val reason = when {
            found.computers.any { it.certificate.username.isEmpty() } -> RefusalReason.NO_SIGNED_USERNAME
            found.computers.isNotEmpty() -> RefusalReason.NOT_OPEN
            found.otherVersion != null -> RefusalReason.OTHER_VERSION
            found.noAccount -> RefusalReason.NO_ACCOUNT
            else -> RefusalReason.NO_COMPUTER
        }
        val namesVersion = reason == RefusalReason.OTHER_VERSION || reason == RefusalReason.NOT_OPEN
        return Refused(reason, otherVersion = if (namesVersion) found.otherVersion else null)
    }

    private fun refusal(answer: Json): Refused {
        val message = answer["message"] as? Json
        return when (refusedKey(answer)) {
            "mobile.errors.notOpen" -> Refused(RefusalReason.NOT_OPEN)
            "mobile.errors.wrongPassword" -> Refused(RefusalReason.WRONG_PASSWORD)
            "mobile.errors.roleNotAllowed" -> Refused(RefusalReason.ROLE_NOT_ALLOWED)
            "mobile.errors.tooManyAttempts" -> {
                val minutes = (message?.get("params") as? Json)?.get("minutes") as? Long
                Refused(RefusalReason.LOCKED, lockMinutes = minutes?.takeIf { it in 0..Int.MAX_VALUE }?.toInt() ?: 1)
            }
            else -> Refused(RefusalReason.FAILED)
        }
    }
}

/** The locale key of a `refused` frame. */
fun refusedKey(answer: Json): String? = if (answer["type"] == "refused") messageKey(answer) else null

fun messageKey(frame: Json): String? = (frame["message"] as? Json)?.get("key") as? String
