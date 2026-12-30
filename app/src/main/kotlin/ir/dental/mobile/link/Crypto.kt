// Keys, the server's signature and the encryption of a link, as the desktop's crate `phone-protocol` (crypto.rs) has them.
// CryptoTest holds the desktop's fixed vectors (src-tauri/src/protocol_vectors.rs): both sides must give the same bytes.
//
// X25519, Ed25519 and XChaCha20-Poly1305 are Google Tink's: Android has none of them on every version this app runs on. Its
// two `internal` classes are the ones that take a nonce and give a plain yes or no; the vectors guard an update of Tink.
//
// Keys are overwritten when they are done with, as far as Java allows: its garbage collector may have moved a copy before.
package ir.dental.mobile.link

import com.google.crypto.tink.aead.internal.InsecureNonceXChaCha20Poly1305
import com.google.crypto.tink.internal.Ed25519
import com.google.crypto.tink.subtle.X25519
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

const val KEY_LENGTH = 32
private const val NONCE_LENGTH = 24
private const val MAC_LENGTH = 16
private const val HMAC = "HmacSHA256"

/** From the system's generator. */
fun randomBytes(length: Int) = ByteArray(length).also(SecureRandom()::nextBytes)

fun wipe(bytes: ByteArray) = bytes.fill(0)

fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

fun hex(bytes: ByteArray): String = buildString {
    for (byte in bytes) append(Character.forDigit(byte.toInt() shr 4 and 15, 16)).append(Character.forDigit(byte.toInt() and 15, 16))
}

/** An X25519 key pair. Takes over [secret]: [close] overwrites it. */
class KeyPair(private val secret: ByteArray = randomBytes(KEY_LENGTH)) {
    val public: ByteArray = X25519.publicFromPrivate(secret)

    /** X25519 with [public]; refuses a key that would make the result predictable (low order), which gives only zeros. */
    fun agree(public: ByteArray): ByteArray {
        val shared = try {
            X25519.computeSharedSecret(secret, public)
        } catch (_: GeneralSecurityException) {
            null
        }
        if (shared == null || shared.all { it == 0.toByte() }) throw LinkRefused("invalid public key")
        return shared
    }

    fun close() = wipe(secret)
}

/** Whether [signature] of [message] is one of the Ed25519 key [publicKey]. */
fun verifySignature(publicKey: ByteArray, message: ByteArray, signature: ByteArray): Boolean = try {
    publicKey.size == KEY_LENGTH && signature.size == 64 && Ed25519.verify(message, signature, publicKey)
} catch (_: GeneralSecurityException) {
    false
}

/** The keys of the two directions of a channel. */
class ChannelKeys(val toComputer: ByteArray, val toPhone: ByteArray)

/** HKDF-SHA256 (RFC 5869) of the handshake's shared secrets. */
fun channelKeys(shared: ByteArray, salt: ByteArray, info: ByteArray): ChannelKeys {
    fun hmac(key: ByteArray, vararg parts: ByteArray): ByteArray = Mac.getInstance(HMAC).run {
        init(SecretKeySpec(key, HMAC))
        parts.forEach(::update)
        doFinal()
    }
    val extracted = hmac(salt, shared)
    val first = hmac(extracted, info, byteArrayOf(1))
    val second = hmac(extracted, first, info, byteArrayOf(2))
    wipe(extracted)
    return ChannelKeys(first, second)
}

/**
 * Encrypts or decrypts one direction of a channel with XChaCha20-Poly1305. Frames must be opened in the order they were
 * sealed: each uses the next counter as its nonce, so a frame replayed, dropped or reordered fails to open.
 */
class ChannelCipher(private val key: ByteArray) {
    private val cipher = InsecureNonceXChaCha20Poly1305(key)
    private var counter = 0L

    /** The counter in little-endian. */
    private fun nextNonce(): ByteArray {
        val count = counter++
        return ByteArray(NONCE_LENGTH) { if (it < 8) (count ushr (8 * it)).toByte() else 0 }
    }

    fun seal(plain: ByteArray): ByteArray = cipher.encrypt(nextNonce(), plain, null)

    fun open(sealed: ByteArray): ByteArray = try {
        val nonce = nextNonce()
        if (sealed.size < MAC_LENGTH) throw GeneralSecurityException()
        cipher.decrypt(nonce, sealed, null)
    } catch (_: GeneralSecurityException) {
        throw LinkRefused("channel frame cannot be opened")
    }

    /** Overwrites the key it took over. */
    fun close() = wipe(key)
}
