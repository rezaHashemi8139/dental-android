package ir.dental.mobile.platform

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import ir.dental.mobile.async.Promise

/** Android's own screens over the app: pickers and the questions for a permission. One answer each; a later call ends an earlier one. */
class Screens(private val activity: Activity) : CameraAccess {
    private val results = HashMap<Int, Promise<Intent?>>()
    private val answers = HashMap<Int, Promise<Access>>()

    /** Calls [orphan] with the answer to a screen that an earlier app process opened. */
    var orphan: (kind: Int, data: Intent) -> Unit = { _, _ -> }

    /** What came back from [intent]; null when the colleague went back. Throws when no app on the phone takes it. */
    suspend fun open(kind: Int, intent: Intent): Intent? {
        @Suppress("DEPRECATION") // The new way needs a library.
        activity.startActivityForResult(intent, kind)
        cancel(kind)
        return Promise<Intent?>().also { results[kind] = it }.await()
    }

    /** Nobody waits for the screen of [kind] any more: it counts as left. */
    fun cancel(kind: Int) {
        results.remove(kind)?.complete(null)
    }

    fun onActivityResult(kind: Int, code: Int, data: Intent?) {
        val answer = data?.takeIf { code == Activity.RESULT_OK }
        val waiting = results.remove(kind)
        if (waiting != null) waiting.complete(answer) else if (answer != null) orphan(kind, answer)
    }

    /** Asks for [permission] if Android has not asked yet. */
    suspend fun ask(permission: String): Access {
        if (activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) return Access.GRANTED
        val kind = ASK + (permission.hashCode() and 0xfff)
        val answer = answers[kind] ?: Promise<Access>().also {
            answers[kind] = it
            activity.requestPermissions(arrayOf(permission), kind)
        }
        return answer.await()
    }

    fun onPermissionResult(kind: Int, permissions: Array<out String>, given: IntArray) {
        val waiting = answers.remove(kind) ?: return
        val permission = permissions.firstOrNull()
        waiting.complete(
            when {
                given.firstOrNull() == PackageManager.PERMISSION_GRANTED -> Access.GRANTED
                // Left without an answer, or it may be asked again.
                permission == null || activity.shouldShowRequestPermissionRationale(permission) -> Access.REFUSED
                else -> Access.REFUSED_FOR_GOOD
            },
        )
    }

    override suspend fun ensure() = ask(android.Manifest.permission.CAMERA) == Access.GRANTED

    override fun openPhoneSettings() {
        runCatching {
            activity.startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", activity.packageName, null)),
            )
        }
    }

    private companion object {
        const val ASK = 0x5000
    }
}
