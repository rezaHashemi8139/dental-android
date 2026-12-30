// The encrypted connection to a computer, over TCP on the clinic network: the phone's side of the desktop's crate
// `phone-protocol` (channel.rs, channel/phone.rs, frames.rs, media.rs, files.rs), bridge version 4.
//
// One-sided: the computer proves who is logged in there with the server's certificate of that colleague's X25519 key; the
// phone proves nothing until it logs in inside the channel. Phone P, computer C, each with a fresh key e, and the
// computer's certified key s_C:
//   1. P -> C: MAGIC || VERSION || e_P
//   2. C -> P: MAGIC || VERSION || READY || e_C || seal(handshake key, certificate of C)
//      (or MAGIC || VERSION || NO_ACCOUNT / OLD_VERSION, and the link closes)
// The handshake key comes from X25519(e_P, e_C) only: it hides the certificate from anyone listening. The channel keys come
// from X25519(e_P, e_C) || X25519(e_P, s_C) with the transcript as the salt, so only the holder of the certificate's private
// key derives them. The computer's first frame, `welcome`, proves it. Frames: a 4-byte big-endian length, then the sealed
// JSON, or a piece of an attachment.
package ir.dental.mobile.link

import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.loop
import java.io.IOException
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.Semaphore
import kotlin.concurrent.thread

/** The bridge protocol's version: a computer of another version is not used (FR-7, AC-59). */
const val BRIDGE_VERSION = 4

/** The largest frame, sealed: anything bigger is a broken or hostile computer. */
const val MAX_FRAME = 1 shl 20

/** The answer to the hello. */
const val MAX_HANDSHAKE_FRAME = 4 * 1024

/** The most bytes of one piece of a photo, recording or file. */
const val PIECE_BYTES = 256 * 1024

/** Pieces on their way at the same time: on a slow network a ping or «توقف» waits behind these only. */
const val PIECES_AHEAD = 2

private val magic = "DMOB".toByteArray()
private const val READY = 0
private const val NO_ACCOUNT = 1
private const val HANDSHAKE_INFO = "dental/phone/v1/handshake"
private const val CHANNEL_INFO = "dental/phone/v1/channel"

/** How a computer answered the phone's hello. */
sealed class Answer

/** The computer holds the key of [certificate], which the server signed: its first frame opened. */
class Open(
    val certificate: PeerCertificate,
    val link: Link,
    /** The Windows hostname, for display only. */
    val hostname: String,
    val mobileAllowed: Boolean,
) : Answer()

/** Nobody is logged in and unlocked there. */
object NoAccount : Answer()

class OtherBridgeVersion(val version: Int) : Answer()

/** Milliseconds that only go forward. */
fun ticks(): Long = System.nanoTime() / 1_000_000

/**
 * Opens a link on [socket], all of it within [time] ms: the certificate must verify with [serverKey] and be unexpired at [now]
 * (unix seconds), and the computer must prove its key. The socket is closed unless the answer is [Open]. Blocks.
 */
fun connect(socket: Socket, serverKey: ByteArray, now: Long, time: Long): Answer {
    val frames = Frames(socket)
    var answer: Answer? = null
    try {
        return handshake(frames, serverKey, now, ticks() + time).also { answer = it }
    } finally {
        if (answer !is Open) frames.close()
    }
}

private fun handshake(frames: Frames, serverKey: ByteArray, now: Long, deadline: Long): Answer {
    val ephemeral = KeyPair()
    val version = byteArrayOf(BRIDGE_VERSION.toByte())
    frames.write(magic + version + ephemeral.public)
    val reply = frames.read(MAX_HANDSHAKE_FRAME, deadline)
    val status = magic.size + 1
    if (reply.size < status + 1 || !reply.copyOf(magic.size).contentEquals(magic)) throw LinkRefused("not a computer")
    val theirs = reply[magic.size].toInt() and 0xff
    if (theirs != BRIDGE_VERSION) return OtherBridgeVersion(theirs)
    when (reply[status].toInt()) {
        READY -> {}
        NO_ACCOUNT -> return NoAccount
        else -> throw LinkRefused("unknown answer")
    }
    val end = status + 1 + KEY_LENGTH
    if (reply.size < end) throw LinkRefused("short reply")
    val computerEphemeral = reply.copyOfRange(status + 1, end)

    val ee = ephemeral.agree(computerEphemeral)
    val handshake = channelKeys(ee, ephemeral.public + computerEphemeral, HANDSHAKE_INFO.toByteArray())
    val opening = ChannelCipher(handshake.toPhone)
    val signed = opening.open(reply.copyOfRange(end, reply.size))
    opening.close()
    wipe(handshake.toComputer)
    val certificate = openCertificate(serverKey, signed)
    if (certificate.expiresAt <= now) throw LinkRefused("certificate expired")

    val es = ephemeral.agree(certificate.publicKey)
    val keys = linkKeys(ee, es, ephemeral.public, computerEphemeral, signed)
    ephemeral.close()
    wipe(ee)
    wipe(es)
    val fromComputer = ChannelCipher(keys.toPhone)
    val welcome = Json.parse(fromComputer.open(frames.read(MAX_FRAME, deadline)))
    if (welcome["type"] != "welcome") throw LinkRefused("no welcome")
    return Open(
        certificate,
        Link(frames, ChannelCipher(keys.toComputer), fromComputer),
        hostname = welcome.text("computer"),
        mobileAllowed = welcome.flag("mobileAllowed"),
    )
}

/** The keys of a channel, bound to both ephemeral keys and the certificate. */
fun linkKeys(
    ee: ByteArray,
    es: ByteArray,
    phoneEphemeral: ByteArray,
    computerEphemeral: ByteArray,
    signed: ByteArray,
): ChannelKeys {
    val shared = ee + es
    val transcript = sha256(magic + BRIDGE_VERSION.toByte() + phoneEphemeral + computerEphemeral + signed)
    return channelKeys(shared, transcript, CHANNEL_INFO.toByteArray()).also { wipe(shared) }
}

/** What a connected computer sends. */
sealed class Incoming

class IncomingFrame(val json: Json) : Incoming()

/** A piece of the file that the computer offered with number [file]. */
class IncomingPiece(val file: Long, val bytes: ByteArray) : Incoming()

/**
 * An open channel. One reader at a time; everything it sends goes out in the order of the calls. A thread of its own reads and
 * decrypts, another one encrypts and writes; they start when they are first needed.
 */
class Link(private val frames: Frames, private val sealing: ChannelCipher, private val opening: ChannelCipher) {
    private val outgoing = LinkedBlockingQueue<ByteArray>()
    private var writes = false

    private val arrived = ArrayDeque<Incoming>()
    private var reads = false

    /** Holds back a sender that is faster than its reader: no more than this many frames wait in memory. */
    private val room = Semaphore(2)

    /** A frame started to arrive and is not in [arrived] yet. */
    private var arriving = false

    /** The incoming side is over; what arrived before can still be read. */
    private var ended: LinkError? = null
    private var destroyed = false
    private var change = Promise<Unit>()

    private fun changed() {
        val changed = change
        change = Promise()
        changed.complete(Unit)
    }

    /** Sends a frame. A link that broke takes it silently: its reader notices. */
    fun send(frame: Json) = write(frame.encode())

    /**
     * Sends a piece of the attachment or file that request [request] announced:
     * `0x00 || request (8 bytes, big-endian) || bytes`. A JSON frame never starts with 0x00.
     */
    fun sendPiece(request: Long, bytes: ByteArray) = write(pieceFrame(request, bytes))

    private fun write(plain: ByteArray) {
        if (destroyed) return
        outgoing += plain
        if (writes) return
        writes = true
        thread(isDaemon = true) {
            try {
                while (true) {
                    val next = outgoing.take()
                    if (next === END) break
                    frames.write(sealing.seal(next))
                    wipe(next)
                }
                frames.finish()
            } catch (_: LinkError) {
            } finally {
                sealing.close()
            }
        }
    }

    private fun startReading() {
        if (reads || destroyed) return
        reads = true
        val home = loop
        fun tell(news: () -> Unit) = home.post {
            if (!destroyed) {
                news()
                changed()
            }
        }
        thread(isDaemon = true) {
            try {
                while (true) {
                    room.acquire()
                    val length = frames.length(MAX_FRAME, null)
                    tell { arriving = true }
                    val next = incoming(opening.open(frames.bytes(length, null)))
                    tell {
                        arriving = false
                        arrived += next
                    }
                }
            } catch (error: Exception) {
                tell { ended = error as? LinkError ?: LinkRefused("invalid frame") }
            } finally {
                opening.close()
            }
        }
    }

    private fun incoming(plain: ByteArray): Incoming {
        if (plain.isEmpty() || plain[0] != 0.toByte()) return IncomingFrame(Json.parse(plain)).also { wipe(plain) }
        if (plain.size !in PIECE_HEAD + 1..PIECE_HEAD + PIECE_BYTES) throw LinkRefused("invalid piece")
        return IncomingPiece(ByteBuffer.wrap(plain).getLong(1), plain.copyOfRange(PIECE_HEAD, plain.size))
    }

    /** Waits until a frame started to arrive or the link closed. */
    suspend fun arrival() {
        startReading()
        while (arrived.isEmpty() && !arriving && ended == null) change.await()
    }

    /** Whether a frame started to arrive within [time] ms; reads nothing of it. */
    suspend fun wait(time: Long): Boolean {
        startReading()
        val deadline = ticks() + time
        while (arrived.isEmpty() && !arriving) {
            // A frame that is refused has arrived: receiving it says so.
            ended?.let { if (it is LinkBroken) throw it else return true }
            if (!change.within(deadline - ticks())) return false
        }
        return true
    }

    /** The next frame, all of it within [time] ms. One too large, not opening or not parsing is refused. */
    suspend fun receive(time: Long): Json = (receiveAny(time) as? IncomingFrame ?: throw LinkRefused("a piece")).json

    /** The next frame or piece, as [receive]. */
    suspend fun receiveAny(time: Long): Incoming {
        startReading()
        val deadline = ticks() + time
        while (arrived.isEmpty()) {
            ended?.let { throw it }
            if (!change.within(deadline - ticks())) throw LinkBroken("too slow")
        }
        room.release()
        return arrived.removeFirst()
    }

    /** Ends the link at once; whoever reads it gets a [LinkBroken]. */
    fun destroy() {
        if (destroyed) return
        destroyed = true
        frames.close()
        arrived.clear()
        arriving = false
        ended = LinkBroken("closed")
        // Lets the two threads go, which overwrite their keys.
        if (writes) outgoing += END else sealing.close()
        if (reads) room.release() else opening.close()
        changed()
    }

    /** Ends the link after [last] arrived: the computer closes it too then. */
    suspend fun closeAfter(last: Json) {
        send(last)
        outgoing += END
        startReading()
        val deadline = ticks() + GOODBYE
        while (ended == null && !destroyed) {
            repeat(arrived.size) {
                arrived.removeFirst()
                room.release()
            }
            if (!change.within(deadline - ticks())) break
        }
        destroy()
    }

    private companion object {
        val END = ByteArray(0)
        const val GOODBYE = 3000L
    }
}

private const val PIECE_HEAD = 9

fun pieceFrame(number: Long, bytes: ByteArray): ByteArray =
    ByteBuffer.allocate(PIECE_HEAD + bytes.size).put(0).putLong(number).put(bytes).array()

/** The frames of a socket: a 4-byte big-endian length, then so many bytes. Its calls block, and throw a [LinkError]. */
class Frames(private val socket: Socket) {
    private val input = socket.getInputStream()
    private val output = socket.getOutputStream()

    fun write(payload: ByteArray) = orBroken {
        output.write(ByteBuffer.allocate(4 + payload.size).putInt(payload.size).put(payload).array())
    }

    /** The next frame, of at most [max] bytes, before [deadline]: a sender trickling bytes cannot hold the link. */
    fun read(max: Int, deadline: Long): ByteArray = bytes(length(max, deadline), deadline)

    /** The length of the next frame; [deadline] null: whenever it comes. */
    fun length(max: Int, deadline: Long?): Int {
        val length = ByteBuffer.wrap(bytes(4, deadline)).getInt()
        if (length !in 0..max) throw LinkRefused("frame too large")
        return length
    }

    fun bytes(length: Int, deadline: Long?): ByteArray = orBroken {
        val taken = ByteArray(length)
        var at = 0
        while (at < length) {
            if (deadline != null) {
                val left = deadline - ticks()
                if (left <= 0) throw LinkBroken("too slow")
                socket.soTimeout = left.toInt()
            }
            val count = input.read(taken, at, length - at)
            if (count < 0) throw LinkBroken("closed")
            at += count
        }
        if (deadline != null) socket.soTimeout = 0
        taken
    }

    /** Says that nothing more follows. */
    fun finish() = orBroken { socket.shutdownOutput() }

    fun close() {
        try {
            socket.close()
        } catch (_: IOException) {
        }
    }

    private inline fun <T> orBroken(work: () -> T): T = try {
        work()
    } catch (_: SocketTimeoutException) {
        throw LinkBroken("too slow")
    } catch (_: IOException) {
        throw LinkBroken("closed")
    }
}
