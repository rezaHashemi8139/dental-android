// The scanner for a QR code and the camera for a photo of a paper. Dark in both themes.
package ir.dental.mobile.ui

import android.view.Gravity
import android.graphics.BitmapFactory
import android.widget.ImageView
import ir.dental.mobile.AppController
import ir.dental.mobile.ScanState
import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.launch
import ir.dental.mobile.async.loop
import ir.dental.mobile.format.t

/** What the scanner's camera view keeps. */
private class Scan {
    var hasFailed = false
}

/**
 * Scans the code on the chosen computer (FR-11 to FR-13). A code of another computer keeps the scanner open (AC-64).
 */
fun Ui.scannerScreen(app: AppController, insets: Pad) {
    val isRead = app.scanState == ScanState.READ
    val computer = app.qrComputer
    box("scanner", look = Look(DARK_VIEW)) {
        val scan = group.keep(::Scan)
        view("camera") {
            val codes = QrReader()
            var last: String? = null
            LiveCamera(it, covers = true, 1280, { image, _ ->
                val text = codes.read(image)
                // The same code is read many times a second: once is enough until another one, or none, is in sight.
                if (text != null && text != last) loop.post { app.submitScan(text) }
                last = text
            }, {
                scan.hasFailed = true
                rebuild()
            })
        }.at(FILL, FILL)
        box("shade", look = Look(0x47000000)).at(FILL, FILL)
        column("front", pad = insets) {
            iconButton(Icons.BACK, t("mobile.qr.back"), app::cancelScan, color = DARK_VIEW_TEXT)
            scroll(pad = Pad(24, 0), center = true) {
                if (computer != null) {
                    row("where", gap = 10, pad = Pad(12, 10), look = Look(0x3DFFFFFF, 14f), center = false) {
                        icon(Icons.COMPUTER, 20, DARK_VIEW_TEXT).at(top = 2)
                        column {
                            // Which computer to look at comes first (AC-72).
                            val text = withHost(computer.hostname) { t("mobile.qr.shownOn", "computer" to it) }
                            text(text, 14, 600, 1.7f, DARK_VIEW_TEXT)
                            text(computer.fullName, 13, height = 1.6f, color = DARK_VIEW_SOFT)
                        }.at(weight = 1f)
                    }.at(bottom = 16).isLive(true)
                }
                text(t("mobile.qr.scanTitle"), 19, 600, 1.5f, DARK_VIEW_TEXT, center = true)
                box("finder") {
                    view("corners", null, ::FinderView).apply { if (isOk != isRead) isOk = isRead }.at(FILL, FILL)
                    if (isRead) {
                        box("read", look = Look(SCAN_OK, 99f)) {
                            icon(Icons.CHECK, 34, DARK_VIEW_TEXT).at(gravity = Gravity.CENTER)
                        }.at(64, 64, gravity = Gravity.CENTER)
                    }
                }.named(t("mobile.qr.viewfinder")).at(236, 236, gravity = Gravity.CENTER, top = 14, bottom = 16)
                when {
                    scan.hasFailed -> text(t("mobile.qr.cameraFailed"), height = 1.7f, color = DARK_VIEW_TEXT, center = true, live = true)
                    isRead -> row("wait", gap = 8) {
                        spinner(DARK_VIEW_SOFT)
                        text(t("mobile.qr.read"), 14, height = 1.7f, color = DARK_VIEW_SOFT, live = true)
                    }.gravity = Gravity.CENTER
                    app.scanState == ScanState.WRONG_COMPUTER -> {
                        val text = withHost(computer?.hostname.orEmpty()) { t("mobile.qr.wrongComputer", "computer" to it) }
                        row("wrong", gap = 8, pad = Pad(12, 8, 16, 8), look = Look(SCAN_WARN_BACKGROUND, edge = AMBER), center = false) {
                            icon(Icons.WARNING, 16, SCAN_WARN_FOREGROUND).at(top = 4)
                            text(text, 14, 500, 1.7f, SCAN_WARN_FOREGROUND, live = true).at(weight = 1f)
                        }
                    }
                    else -> text(t("mobile.qr.scanHint"), 14, height = 1.7f, color = DARK_VIEW_SOFT, center = true)
                }
            }.at(height = 0, weight = 1f)
            button(t("mobile.qr.cancel"), if (isRead) null else app::cancelScan, ButtonLook.ON_DARK, size = 16, height = 48)
                .at(top = 12, bottom = 12, sides = 20)
        }.at(FILL, FILL)
    }.at(FILL, FILL)
}

/** What the camera screen keeps. */
private class Shot(private val app: AppController) {
    var isOpen = false
    var hasFailed = false
    var isTaking = false
    var photo: ByteArray? = null

    /** Wanted from the camera's thread, once enough frames passed: the brightness settles in the first ones. */
    @Volatile
    var wanted: Promise<Frame>? = null
    @Volatile
    var toSkip = 0

    fun take() {
        if (!isOpen || isTaking) return
        isTaking = true
        hasFailed = false
        rebuild()
        launch {
            val arrived = Promise<Frame>()
            toSkip = 3
            wanted = arrived
            var taken: ByteArray? = null
            try {
                if (arrived.within(6_000)) {
                    val frame = arrived.await()
                    taken = app.phoneMedia.photoFromFrame(frame.nv21, frame.width, frame.height, frame.degrees)
                }
            } catch (_: Exception) {
                // Said below.
            }
            wanted = null
            isTaking = false
            photo = taken
            hasFailed = taken == null
            rebuild()
        }
    }
}

/**
 * The in-app camera for a photo of a paper (FR-25). The photo is one frame of the live picture, so it only ever is in memory.
 */
fun Ui.cameraScreen(app: AppController, insets: Pad) {
    box("camera", look = Look(DARK_VIEW)) {
        val shot = group.keep { Shot(app) }
        val photo = shot.photo
        column("front", pad = insets) {
            iconButton(Icons.BACK, t("mobile.qr.back"), { app.closeCamera() }, color = DARK_VIEW_TEXT)
            box("picture") {
                if (!shot.hasFailed || shot.isOpen) {
                    view("camera") {
                        LiveCamera(it, covers = false, 1920, { image, degrees ->
                            val wanted = shot.wanted
                            if (wanted != null && shot.toSkip-- <= 0) {
                                shot.wanted = null
                                val frame = nv21(image, degrees)
                                loop.post { wanted.complete(frame) }
                            }
                        }, {
                            shot.isOpen = false
                            shot.hasFailed = true
                            rebuild()
                        }, {
                            shot.isOpen = true
                            rebuild()
                        })
                    }.at(FILL, FILL)
                }
                if (photo != null) {
                    view("photo", photo) {
                        ImageView(it).apply {
                            setBackgroundColor(DARK_VIEW)
                            setImageBitmap(BitmapFactory.decodeByteArray(photo, 0, photo.size))
                        }
                    }.at(FILL, FILL)
                } else if (!shot.isOpen && !shot.hasFailed) {
                    spinner(DARK_VIEW_SOFT).at(16, 16, gravity = Gravity.CENTER)
                }
            }.at(height = 0, weight = 1f)
            val text = if (photo != null) "check" else if (shot.hasFailed) "cameraFailed" else "cameraHint"
            text(t("mobile.photos.$text"), 14, height = 1.7f, color = DARK_VIEW_SOFT, center = true, live = true)
                .at(top = 12, bottom = 12, sides = 20)
            if (photo != null) {
                row("answers", gap = 10) {
                    button(t("mobile.photos.use"), { app.closeCamera(photo) }, ButtonLook.FILLED, height = 48).at(weight = 1f)
                    val again = {
                        shot.photo = null
                        rebuild()
                    }
                    button(t("mobile.photos.again"), again, ButtonLook.ON_DARK, height = 48, key = "again").at(weight = 1f)
                }.at(bottom = 12, sides = 20)
            } else {
                button(
                    t("mobile.photos.take"),
                    if (shot.isOpen && !shot.isTaking) shot::take else null,
                    ButtonLook.FILLED,
                    Icons.CAMERA,
                    20,
                    height = 48,
                    working = shot.isTaking,
                    key = "take",
                ).at(bottom = 12, sides = 20)
            }
        }.at(FILL, FILL)
    }.at(FILL, FILL)
}
