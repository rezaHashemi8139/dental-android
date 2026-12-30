package ir.dental.mobile.support

import com.google.crypto.tink.subtle.Ed25519Sign
import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.loop
import ir.dental.mobile.link.*
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import kotlin.concurrent.thread

/** Who is logged in on a [TestComputer], with invented keys and people. */
class TestCertificate(
    val username: String = "user10",
    val fullName: String = "Test User",
    val expires: Long = 2000,
    val issued: Long = 0,
    /** Each byte of the colleague's key, and of the server's. */
    val secret: Int = 5,
    val signer: Int = 42,
    /** Each byte of the colleague's id. */
    val user: Int = 10,
    /** Signed as a computer in demo mode does, not by the server. */
    val demo: Boolean = false,
)

private fun field(number: Int, value: ByteArray): ByteArray {
    require(value.size < 0x80)
    return byteArrayOf((number shl 3 or 2).toByte(), value.size.toByte()) + value
}

private fun time(seconds: Long): ByteArray {
    var bytes = byteArrayOf(0x08)
    var left = seconds
    while (left >= 0x80) {
        bytes += (left and 0x7f or 0x80).toByte()
        left = left shr 7
    }
    return bytes + left.toByte()
}

/** A serialized SignedPeerCertificate. */
fun signedCertificate(of: TestCertificate): ByteArray {
    var certificate = field(1, all(7, 16)) + field(2, all(1, 16)) + field(3, all(of.user, 16)) +
        field(4, of.fullName.toByteArray()) + field(5, KeyPair(all(of.secret)).public)
    if (of.issued != 0L) certificate += field(6, time(of.issued))
    certificate += field(7, time(of.expires))
    if (of.username.isNotEmpty()) certificate += field(8, of.username.toByteArray())
    val seed = if (of.demo) "dental/demo-mode/signing-key/v1!".toByteArray() else all(of.signer)
    val signature = Ed25519Sign(seed).sign("dental/peer-certificate/v1".toByteArray() + certificate)
    return field(1, certificate) + field(2, signature)
}

fun signingPublicKey(seed: Int): ByteArray = Ed25519Sign.KeyPair.newKeyPairFromSeed(all(seed)).publicKey

/** The public key of the tests' server. */
val testServerKey: ByteArray get() = signingPublicKey(42)

/** What a phone keeps, in memory. */
open class MemoryKeys(private val androidId: String = "1f2e3d4c5b6a7988") : PhoneKeys {
    @Volatile
    var kept: ByteArray? = null

    /** The phone's keystore fails. */
    @Volatile
    var broken = false

    override fun read(): ByteArray? {
        check(!broken)
        return kept
    }

    override fun write(bytes: ByteArray) {
        check(!broken)
        kept = bytes
    }

    override fun device(): Device {
        check(!broken)
        return Device(androidId, "My Phone", "Test Phone")
    }
}

/** What a phone with [MemoryKeys] says of itself: the id is SHA-256 of "dental/phone/v1/id:1f2e3d4c5b6a7988". */
val testPhone = Json(
    "id" to "d13e2fe3a5a4490bff1ba279d38b8bb84fe2d4ad7400991ec53d447fd9daac2c",
    "name" to "My Phone",
    "model" to "Test Phone",
)

/** The network of a test: it opens loopback, and its certificates are valid at 1000. */
fun testComputers(keys: PhoneKeys = MemoryKeys()) = Computers(
    KnownComputers(keys),
    key = testServerKey,
    mayOpen = { InetAddress.getByAddress(it).isLoopbackAddress },
    now = { 1000 },
)

fun loopbackServer() = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))

val ServerSocket.at get() = Address("127.0.0.1", localPort)

/** Things that come one by one from other threads. Used on the loop's thread only. */
class Arrivals<T> {
    private val items = ArrayDeque<T>()
    private var change = Promise<Unit>()
    private var isOver = false

    private fun changed() {
        val changed = change
        change = Promise()
        changed.complete(Unit)
    }

    fun add(item: T) {
        items += item
        changed()
    }

    fun end() {
        isOver = true
        changed()
    }

    /** Whether something is there within [time] ms; throws when nothing can come any more. */
    suspend fun wait(time: Long): Boolean {
        val deadline = ticks() + time
        while (items.isEmpty()) {
            if (isOver) throw LinkBroken("left")
            if (!change.within(deadline - ticks())) return false
        }
        return true
    }

    suspend fun next(time: Long): T {
        if (!wait(time)) throw AssertionError("nothing came")
        return items.removeFirst()
    }
}

/**
 * A clinic's computer on loopback: the other side of the handshake. CryptoTest checks the keys of both sides against the
 * desktop's own vectors.
 */
class TestComputer(
    /** Null: nobody is logged in. */
    @Volatile var certificate: TestCertificate? = TestCertificate(),
) {
    private val server = loopbackServer()
    private val home = loop

    @Volatile
    var mobileAllowed = true

    @Volatile
    var version = BRIDGE_VERSION

    /** The key it derives the channel with, when it only copied the certificate. */
    @Volatile
    var otherSecret: Int? = null

    /** The links that phones opened and nobody took with [next] yet. */
    private val links = Arrivals<Desk>()

    val at get() = server.at

    init {
        thread(isDaemon = true) {
            try {
                while (true) server.accept().let { thread(isDaemon = true) { accept(it) } }
            } catch (_: Exception) {
            }
        }
    }

    /** The computer's end of the next link. */
    suspend fun next(): Desk = links.next(8000)

    fun stop() = server.close()

    private fun accept(socket: Socket) {
        val frames = Frames(socket)
        try {
            val hello = frames.read(MAX_HANDSHAKE_FRAME, ticks() + 5000)
            val head = "DMOB".toByteArray() + version.toByte()
            val me = certificate
            if (hello[4].toInt() != version || me == null) {
                frames.write(head + (if (me == null) 1 else 2).toByte())
                return frames.finish()
            }
            val phone = hello.copyOfRange(5, hello.size)
            val ephemeral = KeyPair()
            val signed = signedCertificate(me)
            val ee = ephemeral.agree(phone)
            val handshake = channelKeys(ee, phone + ephemeral.public, "dental/phone/v1/handshake".toByteArray())
            frames.write(head + 0 + ephemeral.public + ChannelCipher(handshake.toPhone).seal(signed))
            val es = KeyPair(all(otherSecret ?: me.secret)).agree(phone)
            val keys = linkKeys(ee, es, phone, ephemeral.public, signed)
            val desk = Desk(home, frames, ChannelCipher(keys.toPhone), ChannelCipher(keys.toComputer))
            desk.send(Json("type" to "welcome", "computer" to "DESKTOP-TEST", "mobileAllowed" to mobileAllowed))
            home.post { links.add(desk) }
        } catch (_: Exception) {
            frames.close()
        }
    }
}

/** The computer's end of a link. */
class Desk(
    home: ir.dental.mobile.async.Loop,
    private val frames: Frames,
    private val sealing: ChannelCipher,
    opening: ChannelCipher,
) {
    private val arrived = Arrivals<ByteArray>()
    private val writer = Executors.newSingleThreadExecutor { Thread(it).apply { isDaemon = true } }

    init {
        thread(isDaemon = true) {
            try {
                while (true) {
                    val plain = opening.open(frames.bytes(frames.length(MAX_FRAME, null), null))
                    home.post { arrived.add(plain) }
                }
            } catch (_: Exception) {
                home.post { arrived.end() }
            }
        }
    }

    fun send(frame: Json) = sendPlain(frame.encode())

    fun sendText(text: String) = sendPlain(text.toByteArray())

    fun sendPiece(file: Long, bytes: ByteArray) = sendPlain(pieceFrame(file, bytes))

    private fun sendPlain(plain: ByteArray) = sendRaw(seal(plain))

    /** The next frame as it goes over the network. */
    fun seal(plain: ByteArray): ByteArray = sealing.seal(plain)

    /** Bytes that somebody on the network sends in the computer's place. */
    fun sendRaw(sealed: ByteArray) = writer.execute { runCatching { frames.write(sealed) } }

    /** The phone's next frame. */
    suspend fun receive(): Json = Json.parse(arrived.next(5000))

    /** The bytes of the phone's next frame, a piece of the attachment of request [request]. */
    suspend fun receivePiece(request: Long): ByteArray {
        val plain = arrived.next(5000)
        check(plain[0] == 0.toByte()) { "no piece" }
        check(ByteBuffer.wrap(plain).getLong(1) == request) { "a piece of another one" }
        return plain.copyOfRange(9, plain.size)
    }

    /** Whether the phone is silent for [time]. */
    suspend fun isQuiet(time: Long = 700): Boolean = !arrived.wait(time)

    /** Whether the phone closed the link, without another word. */
    suspend fun isLeft(): Boolean = try {
        arrived.wait(5000)
        false
    } catch (_: LinkBroken) {
        true
    }

    /** What was sent before still arrives. */
    fun dropLink() = writer.execute { frames.close() }
}
