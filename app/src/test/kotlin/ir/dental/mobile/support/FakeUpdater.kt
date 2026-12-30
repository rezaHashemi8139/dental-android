package ir.dental.mobile.support

import ir.dental.mobile.async.Promise
import ir.dental.mobile.update.NewVersion
import ir.dental.mobile.update.Updater
import java.net.URL

fun newVersion(name: String, required: Boolean = false) = NewVersion(name, required, "", URL("https://server/app.apk"), "")

class FakeUpdater : Updater {
    var found: Promise<NewVersion?> = done(null)
    var checks = 0
    var installation = Promise<Unit>()
    val installed = ArrayList<String>()
    var progress: (Double) -> Unit = {}

    override suspend fun newest(): NewVersion? {
        checks++
        return found.await()
    }

    override suspend fun install(version: NewVersion, onProgress: (Double) -> Unit) {
        installed += version.name
        progress = onProgress
        installation.await()
    }
}
