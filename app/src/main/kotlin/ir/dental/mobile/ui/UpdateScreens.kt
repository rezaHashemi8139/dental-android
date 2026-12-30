// A new version of this app: offered, or required before anything else.
package ir.dental.mobile.ui

import ir.dental.mobile.BuildConfig
import ir.dental.mobile.format.t
import ir.dental.mobile.update.Updates

private fun Ui.progressAndFailure(updates: Updates) {
    if (updates.installing) {
        val isHere = updates.percent == 100
        progress(if (isHere) null else updates.percent / 100.0)
        muted(if (isHere) t("update.installing") else t("update.downloadingPercent", "percent" to updates.percent))
    }
    val failure = updates.failure ?: return
    val key = if (failure == Updates.Failure.DOWNLOAD) "mobile.update.downloadFailed" else "mobile.update.installFailed"
    statusLine(t(key), Tone.ERROR, Icons.ERROR)
}

/** A newer version that is not required: now or later. */
fun Ui.updateQuestion(updates: Updates, insets: Pad) {
    val version = updates.available ?: return
    question(
        t("update.available", "version" to version.name),
        t("update.install"),
        updates::install,
        updates::later,
        insets,
        cancelLabel = t("update.later"),
        working = updates.installing,
    ) {
        if (version.notes.isNotEmpty()) text(version.notes, height = 1.7f)
        text(t("mobile.update.description", "current" to BuildConfig.VERSION_NAME), height = 1.7f)
        progressAndFailure(updates)
    }
}

/** In the place of every other screen, while this version may not be used any more. */
fun Ui.updateRequiredScreen(updates: Updates, insets: Pad) {
    val version = updates.available ?: return
    column("update", pad = Pad(insets.left + 20, insets.top + 20, insets.right + 20, insets.bottom + 16)) {
        scroll(gap = 12, pad = Pad(0, 32, 0, 16), center = true) {
            logo()
            text(t("update.required.title"), 20, 700, center = true)
            text(t("mobile.update.required", "current" to BuildConfig.VERSION_NAME, "version" to version.name), 15, height = 1.8f, center = true)
            if (version.notes.isNotEmpty()) muted(version.notes, 14).at(FILL)
            progressAndFailure(updates)
            muted(t("mobile.update.closes"))
        }.at(weight = 1f, height = 0)
        button(
            t(if (updates.installing) "update.installing" else "update.install"),
            if (updates.installing) null else updates::install,
            ButtonLook.FILLED,
            icon = Icons.DOWNLOAD,
            size = 16,
            height = 48,
            working = updates.installing,
            key = "install",
        )
    }.at(FILL, FILL)
}
