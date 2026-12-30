// The server's certificate of a colleague's X25519 key: PeerCertificate and SignedPeerCertificate of the server's
// crypto.proto, and how the phone checks them (certificate.rs and pairing.rs of the desktop's crate `phone-protocol`).
package ir.dental.mobile.link

/** Prefix of what the server signs for a certificate, so its signature never passes for one of something else. */
private const val SIGNATURE_CONTEXT = "dental/peer-certificate/v1"

/** A UUID. */
private const val ID_LENGTH = 16

private val invalid get() = LinkRefused("invalid certificate")

/** Who is logged in on a computer, signed by the server, or by a computer in demo mode for itself. */
class PeerCertificate(
    /** The colleague's X25519 key on that computer, 32 bytes. */
    val publicKey: ByteArray,
    /**
     * Stands for this colleague on this installation of the clinic, whatever the key of the current login is; null when the
     * certificate does not say.
     */
    val account: String? = null,
    val fullName: String = "",
    /** The login name as stored; empty in certificates from before the field existed. */
    val username: String = "",
    /** Unix seconds; 0 when missing. */
    val issuedAt: Long = 0,
    val expiresAt: Long = 0,
    /** Anyone can make such a certificate: the computer gets no password but the demo's. */
    val isDemo: Boolean = false,
) {
    /** Stands for [publicKey]: the id of a computer in the list, and what a QR code carries. */
    val fingerprint: String = keyFingerprint(publicKey)

    /**
     * Whether the password typed for [typed] may be sent to this computer at [now], in unix seconds (MC-5): the certificate is
     * unexpired and names exactly this account. Usernames are ASCII, so nothing that only looks alike matches.
     */
    fun mayGetPasswordOf(typed: String, now: Long): Boolean =
        expiresAt > now && username.isNotEmpty() && username.all { it < '\u0080' } &&
            asciiLower(typed.trim()) == asciiLower(username)
}

/** Kotlin's own `lowercase` also turns the Kelvin sign into an ASCII k. */
private fun asciiLower(text: String) = String(CharArray(text.length) { if (text[it] in 'A'..'Z') text[it] + 0x20 else text[it] })

/** The first 16 bytes of the SHA-256 of a certificate's key, in hex. */
fun keyFingerprint(publicKey: ByteArray): String = hex(sha256(publicKey).copyOf(16))

/** The certificate in [signed], a serialized SignedPeerCertificate, if the server signed it, or if it is the demo's. */
fun openCertificate(serverKey: ByteArray, signed: ByteArray): PeerCertificate {
    var certificate = ByteArray(0)
    var signature = ByteArray(0)
    readFields(signed) { field, value ->
        if (field == 1) certificate = bytes(value)
        if (field == 2) signature = bytes(value)
    }
    val message = SIGNATURE_CONTEXT.toByteArray() + certificate
    val isDemo = !verifySignature(serverKey, message, signature)
    if (isDemo && !verifySignature(demoKey(), message, signature)) throw invalid

    var publicKey = ByteArray(0)
    // The clinic, the installation and the user.
    val ids = Array(3) { ByteArray(0) }
    var fullName = ""
    var username = ""
    var issuedAt = 0L
    var expiresAt = 0L
    readFields(certificate) { field, value ->
        when (field) {
            1, 2, 3 -> ids[field - 1] = bytes(value)
            4 -> fullName = text(value)
            5 -> publicKey = bytes(value)
            6 -> issuedAt = seconds(value)
            7 -> expiresAt = seconds(value)
            8 -> username = text(value)
        }
    }
    if (publicKey.size != KEY_LENGTH || (isDemo && username != DEMO_USERNAME)) throw invalid
    return PeerCertificate(
        publicKey = publicKey,
        account = if (ids.all { it.size == ID_LENGTH }) ids.joinToString(".", transform = ::hex) else null,
        fullName = fullName,
        username = username,
        issuedAt = issuedAt,
        expiresAt = expiresAt,
        isDemo = isDemo,
    )
}

// Protocol Buffers, as much of it as these messages need.

/** Calls [field] with the number and value of every field: a [Long] for a varint, bytes for the rest. */
private fun readFields(message: ByteArray, field: (number: Int, value: Any) -> Unit) {
    var at = 0

    fun varint(): Long {
        var value = 0L
        for (shift in 0 until 70 step 7) {
            if (at >= message.size) throw invalid
            val byte = message[at++].toLong()
            value = value or ((byte and 0x7f) shl shift)
            if (byte >= 0) return value
        }
        throw invalid
    }

    fun take(length: Long): ByteArray {
        if (length < 0 || length > message.size - at) throw invalid
        val end = at + length.toInt()
        return message.copyOfRange(at, end).also { at = end }
    }

    while (at < message.size) {
        val key = varint()
        val number = key shr 3
        if (number !in 1..Int.MAX_VALUE) throw invalid
        field(
            number.toInt(),
            when ((key and 7).toInt()) {
                0 -> varint()
                1 -> take(8)
                2 -> take(varint())
                5 -> take(4)
                else -> throw invalid
            },
        )
    }
}

private fun bytes(value: Any) = value as? ByteArray ?: throw invalid

private fun text(value: Any): String = try {
    bytes(value).decodeToString(throwOnInvalidSequence = true)
} catch (_: CharacterCodingException) {
    throw invalid
}

/** The seconds of a google.protobuf.Timestamp. */
private fun seconds(value: Any): Long {
    var seconds = 0L
    readFields(bytes(value)) { field, inner -> if (field == 1) seconds = inner as? Long ?: throw invalid }
    return seconds
}
