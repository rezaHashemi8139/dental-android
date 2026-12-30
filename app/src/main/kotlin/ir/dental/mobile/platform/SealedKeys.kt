package ir.dental.mobile.platform

import android.content.Context
import android.os.Build
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import ir.dental.mobile.link.Device
import ir.dental.mobile.link.PhoneKeys
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * What the app keeps between two starts: the keys this phone shows to ask a computer for a QR code (KnownComputers.kt), and
 * nothing else. They are in one file of the app's own folder, sealed with AES-256-GCM. The key that opens it never leaves
 * Android's keystore, so a copy of the file is useless on another phone. The app is never backed up (AndroidManifest.xml).
 */
class SealedKeys(private val context: Context) : PhoneKeys {
    private val file = AtomicFile(File(context.noBackupFilesDir, FILE))

    /**
     * What tells this phone from others. Android itself keeps the id, for this app alone: it stays the same when the app is
     * installed again, and changes with a factory reset or another signing key. The name is the one its owner chose in
     * Android's settings.
     */
    override fun device(): Device {
        val settings = context.contentResolver
        return Device(
            id = runCatching { Settings.Secure.getString(settings, Settings.Secure.ANDROID_ID) }.getOrNull(),
            name = runCatching { Settings.Global.getString(settings, Settings.Global.DEVICE_NAME) }.getOrNull(),
            model = "${Build.MANUFACTURER} ${Build.MODEL}",
        )
    }

    /** Null also when it cannot be opened any more, such as after the keystore was emptied. */
    override fun read(): ByteArray? {
        val sealed = try {
            file.readFully()
        } catch (_: FileNotFoundException) {
            return null
        }
        if (sealed.size <= NONCE_BYTES) return null
        return try {
            val cipher = Cipher.getInstance(CIPHER)
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, sealed, 0, NONCE_BYTES))
            cipher.doFinal(sealed, NONCE_BYTES, sealed.size - NONCE_BYTES)
        } catch (_: GeneralSecurityException) {
            null
        }
    }

    override fun write(bytes: ByteArray) {
        val cipher = Cipher.getInstance(CIPHER)
        // The keystore chooses a new nonce each time.
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val sealed = cipher.iv + cipher.doFinal(bytes)
        bytes.fill(0)
        val out = file.startWrite()
        try {
            out.write(sealed)
            file.finishWrite(out)
        } catch (e: IOException) {
            file.failWrite(out)
            throw e
        }
    }

    private fun key(): SecretKey {
        val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val purposes = KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        val spec = KeyGenParameterSpec.Builder(ALIAS, purposes)
            .setKeySize(KEY_BITS)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).apply { init(spec) }.generateKey()
    }

    private companion object {
        const val FILE = "computers"
        const val KEYSTORE = "AndroidKeyStore"
        const val ALIAS = "computers"
        const val CIPHER = "AES/GCM/NoPadding"
        const val KEY_BITS = 256
        const val NONCE_BYTES = 12
        const val TAG_BITS = 128
    }
}
