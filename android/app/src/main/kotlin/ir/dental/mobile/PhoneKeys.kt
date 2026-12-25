package ir.dental.mobile

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * What lib/platform/phone_keys.dart keeps between two starts of the app: the keys this phone shows to ask a computer for a QR
 * code, and nothing else. They are in one file of the app's own folder, sealed with AES-256-GCM. The key that opens it never
 * leaves Android's keystore, so a copy of the file is useless on another phone. The app is never backed up (AndroidManifest.xml).
 */
class PhoneKeys(private val context: Context, messenger: BinaryMessenger) {
    private val file = AtomicFile(File(context.noBackupFilesDir, FILE))
    private val main = Handler(Looper.getMainLooper())

    /** The keystore may take a moment, and every call waits for the one before it. */
    private val work = Executors.newSingleThreadExecutor()

    init {
        MethodChannel(messenger, "ir.dental.mobile/keys").setMethodCallHandler(::handle)
    }

    fun close() = work.shutdown()

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "read" -> inOrder(result) { read() }
            "write" -> {
                val plain = call.arguments<ByteArray>()!!
                inOrder(result) {
                    write(plain)
                    null
                }
            }
            "device" -> result.success(device())
            else -> result.notImplemented()
        }
    }

    /**
     * What tells this phone from others. Android itself keeps the id, for this app alone: it stays the same when the app is
     * installed again, and changes with a factory reset or another signing key. The name is the one its owner chose in Android's settings.
     */
    private fun device(): Map<String, String?> {
        val settings = context.contentResolver
        return mapOf(
            "id" to runCatching { Settings.Secure.getString(settings, Settings.Secure.ANDROID_ID) }.getOrNull(),
            "name" to runCatching { Settings.Global.getString(settings, Settings.Global.DEVICE_NAME) }.getOrNull(),
            "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
        )
    }

    private fun inOrder(result: MethodChannel.Result, job: () -> Any?) {
        work.execute {
            val answer = runCatching(job)
            main.post {
                // Without the error's text: only that it failed.
                answer.fold(result::success) { result.error("failed", null, null) }
            }
        }
    }

    /** Null: nothing is kept, or it cannot be opened any more, such as after the keystore was emptied. */
    private fun read(): ByteArray? {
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

    private fun write(plain: ByteArray) {
        val cipher = Cipher.getInstance(CIPHER)
        // The keystore chooses a new nonce each time.
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val sealed = cipher.iv + cipher.doFinal(plain)
        plain.fill(0)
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
