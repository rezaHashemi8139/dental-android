// The computers that know this phone. After a login with the password the computer gives the phone a key; only with it does
// it show a QR code the next time. A key belongs to one colleague on one installation, and is sent to no other: which one a
// computer is, the server signed in its certificate. Keys are never printed, and never reach the screens.
package ir.dental.mobile.link

import ir.dental.mobile.async.InOrder
import ir.dental.mobile.async.inBackground

/** More than a colleague ever uses; the oldest goes first. */
private const val MAX_KNOWN = 32
private const val MAX_NAME = 64
private const val ID_LABEL = "dental/phone/v1/id:"

/** What the phone keeps, and says of itself. Every call may block or fail. */
interface PhoneKeys {
    /** What [write] kept last; null when there is nothing. */
    fun read(): ByteArray?

    fun write(bytes: ByteArray)

    fun device(): Device
}

class Device(val id: String?, val name: String?, val model: String?)

class KnownComputers(private val phone: PhoneKeys) {
    /** The key of each [PeerCertificate.account], the oldest first. */
    private var keys: LinkedHashMap<String, String>? = null
    private val changes = InOrder()

    /** The key for the colleague of [certificate] on that computer; null: it does not know this phone. */
    suspend fun keyFor(certificate: PeerCertificate): String? {
        changes.settled()
        return read()[certificate.account ?: return null]
    }

    /** The computer of [certificate] gave this phone [key]. When the phone cannot keep it, it serves until the app closes. */
    fun remember(certificate: PeerCertificate, key: String) = change(certificate) { keys, account ->
        keys.remove(account)
        keys[account] = key
        while (keys.size > MAX_KNOWN) keys.remove(keys.keys.first())
    }

    /** The computer of [certificate] does not know [key] any more. A newer one stays. */
    fun forget(certificate: PeerCertificate, key: String) = change(certificate) { keys, account ->
        if (keys[account] == key) keys.remove(account)
    }

    /**
     * How this phone describes itself, so that the computer can tell whether it was here before. The id is a hash of Android's,
     * null when Android gives none. It proves nothing, as any app could send it: only the key does.
     */
    suspend fun phone(): Json {
        val device = inBackground { runCatching(phone::device).getOrNull() }
        fun short(text: String?): String {
            val name = text.orEmpty().trim()
            return if (name.codePointCount(0, name.length) <= MAX_NAME) name else name.substring(0, name.offsetByCodePoints(0, MAX_NAME))
        }
        return Json(
            "id" to device?.id?.takeIf { it.isNotEmpty() }?.let { hex(sha256((ID_LABEL + it).toByteArray())) },
            "name" to short(device?.name),
            "model" to short(device?.model),
        )
    }

    private fun change(certificate: PeerCertificate, work: (LinkedHashMap<String, String>, String) -> Unit) {
        val account = certificate.account ?: return
        changes.run {
            val keys = read()
            work(keys, account)
            val bytes = Json(LinkedHashMap<String, Any?>(keys)).encode()
            inBackground { runCatching { phone.write(bytes) } }
        }
    }

    /** Anything unreadable counts as nothing: the colleague logs in with the password again. */
    private suspend fun read(): LinkedHashMap<String, String> {
        keys?.let { return it }
        val kept = inBackground {
            runCatching {
                val json = phone.read()?.let(Json::parse) ?: return@runCatching null
                json.keys.associateWithTo(LinkedHashMap()) { json.text(it) }
            }.getOrNull()
        }
        // Read at the same time by another one.
        return keys ?: (kept ?: LinkedHashMap()).also { keys = it }
    }
}

/** Whether [key] has the form of a computer's key: 32 bytes in lower-case hex. */
fun isPhoneKey(key: String): Boolean = isHex(key, 64)

fun isHex(text: String, length: Int): Boolean = text.length == length && text.all { it in '0'..'9' || it in 'a'..'f' }
