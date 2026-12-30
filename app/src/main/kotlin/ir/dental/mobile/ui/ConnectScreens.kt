// Before a session: the password, the list for a QR code, and the refused camera. And while a session comes back.
package ir.dental.mobile.ui

import android.text.InputType
import android.text.method.PasswordTransformationMethod
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.ImageView
import ir.dental.mobile.AppController
import ir.dental.mobile.QrListMessage
import ir.dental.mobile.async.Draft
import ir.dental.mobile.async.launch
import ir.dental.mobile.async.loop
import ir.dental.mobile.bridge.*
import ir.dental.mobile.format.t

/** What is typed on the connect screen. Fields start empty; nothing is pre-filled. */
class ConnectState(private val app: AppController) {
    val username = Draft().apply { text = app.username }
    val password = Draft()
    var showsPassword = false
    val isEmpty get() = username.text.isEmpty() && password.text.isEmpty()
    private var longAbsences = app.longAbsences

    init {
        username.listen { rebuild() }
        password.listen { rebuild() }
    }

    /** A typed, unsent password does not outlive 2 minutes in the background. */
    fun check() {
        if (app.longAbsences == longAbsences) return
        longAbsences = app.longAbsences
        password.text = ""
        showsPassword = false
    }

    fun submit(passwordField: EditText?) {
        val name = username.text.trim()
        if (name.isEmpty() || password.text.isEmpty()) return
        launch {
            app.login(name, password.text).await()
            // FR-8: the password is never kept after the attempt.
            password.text = ""
            if (app.refusal?.reason != RefusalReason.WRONG_PASSWORD || passwordField?.isAttachedToWindow != true) return@launch
            // It was closed for touches while the computer answered: after the next drawing it is open.
            passwordField.post {
                passwordField.requestFocus()
                passwordField.context.getSystemService(InputMethodManager::class.java).showSoftInput(passwordField, 0)
            }
        }
    }
}

/** Method a, and the way to method b (Flow A; FR-2 to FR-9). */
fun Ui.connectScreen(app: AppController, state: ConnectState, insets: Pad) {
    state.check()
    val busy = app.signingIn || app.requestingQr
    val blocked = app.blockedByDiscovery
    val isWrong = app.refusal?.reason == RefusalReason.WRONG_PASSWORD
    var passwordField: EditText? = null
    val submit = { state.submit(passwordField) }
    scroll("connect", pad = Pad(insets.left + 20, insets.top + 20, insets.right + 20, insets.bottom + 16)) {
        column(center = true) {
            logo().at(56, 56, top = 8, bottom = 8)
            text(t("assistant.title"), 22, 700, center = true)
            text(t("mobile.connect.subtitle"), 15, color = colors.mutedForeground, center = true)
        }.at(bottom = 16)
        app.endReason?.let {
            column("ended") { alertBox(Tone.INFO, Icons.POWER_OFF, endText(it)) }.at(bottom = 16)
        }
        if (app.loginFirst) column("first") { alertBox(Tone.INFO, Icons.INFO, t("mobile.connect.loginFirst")) }.at(bottom = 16)
        if (app.discovery.status != DiscoveryStatus.FOUND) {
            column("discovery") {
                if (app.discovery.status == DiscoveryStatus.SEARCHING) {
                    row(gap = 8) {
                        spinner()
                        muted(t("mobile.connect.searching"), 14, 1.43f)
                    }.apply {
                        gravity = Gravity.CENTER
                        isLive(true)
                    }
                } else {
                    discoveryProblem(app)
                }
            }.at(bottom = 16)
        }
        app.refusal?.let { refusal ->
            // A wrong password shows at its field. Another version shows once: by the search, when it found the same.
            val shows = when (refusal.reason) {
                RefusalReason.WRONG_PASSWORD, RefusalReason.NO_COMPUTER, RefusalReason.NO_ACCOUNT -> false
                RefusalReason.OTHER_VERSION -> app.discovery.status != DiscoveryStatus.OTHER_VERSION
                else -> true
            }
            if (shows) column("refusal") { refusalBox(refusal, app.mayUseQr) }.at(bottom = 14)
        }

        text(t("auth.fields.username"), weight = 500).at(bottom = 6)
        credential(state.username, "username", !busy, t("auth.fields.username")) {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
            imeOptions = imeOptions or EditorInfo.IME_ACTION_NEXT
            setAutofillHints(View.AUTOFILL_HINT_USERNAME)
        }.at(bottom = 14)
        text(t("auth.fields.password"), weight = 500).at(bottom = 6)
        box("password") {
            passwordField = credential(
                state.password,
                "password",
                !busy,
                t("auth.fields.password"),
                isWrong,
                // The button lies at the end, which is on the left.
                Pad(48, 12, 14, 12),
            ) {
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
                imeOptions = imeOptions or EditorInfo.IME_ACTION_DONE
                setAutofillHints(View.AUTOFILL_HINT_PASSWORD)
            }.apply {
                val isHidden = transformationMethod is PasswordTransformationMethod
                if (isHidden == state.showsPassword) {
                    val at = selectionStart
                    transformationMethod = if (state.showsPassword) null else PasswordTransformationMethod.getInstance()
                    setSelection(at)
                }
                setOnEditorActionListener { _, _, _ ->
                    if (!app.blockedByDiscovery) submit()
                    true
                }
            }.at(FILL)
            iconButton(
                if (state.showsPassword) Icons.HIDE else Icons.SHOW,
                t(if (state.showsPassword) "mobile.connect.hidePassword" else "mobile.connect.showPassword"),
                if (busy) null else ({
                    state.showsPassword = !state.showsPassword
                    rebuild()
                }),
                color = colors.mutedForeground,
            ).at(TOUCH, TOUCH, gravity = Gravity.END or Gravity.CENTER_VERTICAL, sides = 2)
        }
        if (isWrong) text(t("mobile.errors.wrongPassword"), 12, color = colors.errorForeground, live = true).at(top = 4, sides = 14)
        button(
            t(if (app.signingIn) "auth.login.working" else "auth.login.submit"),
            if (busy || blocked) null else submit,
            ButtonLook.FILLED,
            size = 16,
            height = 48,
            working = app.signingIn,
            key = "login",
        ).at(top = 14)
        row(gap = 12) {
            divider().at(weight = 1f, height = 1)
            muted(t("mobile.connect.or"), height = 1.43f)
            divider().at(weight = 1f, height = 1)
        }.at(top = 14, bottom = 14)
        button(
            t("mobile.connect.qrLogin"),
            if (busy || blocked) null else app::startQr,
            icon = Icons.QR,
            iconSize = 24,
            size = 16,
            height = 48,
            key = "qr",
        ).at(bottom = 20)
        note(t("mobile.connect.kept"), Icons.INFO, 15, 13, 1.7f, 8)
        space(6)
        note(t("mobile.connect.footer"), Icons.LOCK, 15, 13, 1.7f, 8)
    }.at(FILL, FILL)
}

/** The username or the password: Latin, from left to right, at the start of the line. */
private inline fun Ui.credential(
    draft: Draft,
    key: String,
    enabled: Boolean,
    label: String,
    isWrong: Boolean = false,
    pad: Pad = Pad(14, 12),
    crossinline setUp: EditText.() -> Unit,
): EditText {
    var isFocused = false
    for (i in 0 until group.childCount) group.getChildAt(i).memory.let { if (it.key == key) isFocused = group.getChildAt(i).isFocused }
    return field(draft, key, enabled, label, look = fieldLook(isWrong, isFocused), pad = pad, latin = true) {
        textDirection = View.TEXT_DIRECTION_LTR
        gravity = Gravity.START or Gravity.CENTER_VERTICAL
        setUp()
        setOnFocusChangeListener { view, has -> view.looks(fieldLook(isFocused = has)) }
    }
}

private fun endText(reason: EndReason) = when (reason) {
    EndReason.COMPUTER_SESSION_ENDED -> t("mobile.ended.locked")
    EndReason.LINK_LOST -> t("mobile.ended.lost")
    EndReason.REPLACED -> t("mobile.ended.replaced")
    EndReason.ROLE_REMOVED -> roleText()
    EndReason.BY_COMPUTER -> t("mobile.ended.byComputer")
}

private fun roleText() = t("mobile.errors.roleNotAllowed", "permission" to t("roles.permissions.mobile.use"))

/** Which side to update (FR-7 b). */
private fun versionText(version: OtherVersion?) = t(
    when (version) {
        OtherVersion.COMPUTER_OLDER -> "mobile.errors.updateComputer"
        OtherVersion.PHONE_OLDER -> "mobile.errors.updatePhone"
        else -> "mobile.errors.updateBoth"
    },
)

/** Why no computer can be connected to. */
private fun Ui.discoveryProblem(app: AppController) {
    when (app.discovery.status) {
        DiscoveryStatus.NO_COMPUTER ->
            alertBox(Tone.WARN, Icons.NO_WIFI, t("mobile.errors.noComputer"), listOf(t("mobile.errors.noComputerHint"))) {
                searchAgain(app::searchAgain)
            }
        DiscoveryStatus.OTHER_VERSION ->
            alertBox(Tone.WARN, Icons.INFO, versionText(app.discovery.otherVersion)) {
                if (app.updates.available != null) {
                    button(t("update.install"), app.updates::ask, icon = Icons.DOWNLOAD, key = "update").at(WRAP)
                }
                searchAgain(app::searchAgain)
            }
        else ->
            alertBox(Tone.WARN, Icons.COMPUTER, t("mobile.errors.noAccount"), listOf(t("mobile.errors.signInFirst"))) {
                searchAgain(app::searchAgain)
            }
    }
}

/** [mayUseQr]: a QR code is another way in. */
private fun Ui.refusalBox(refusal: Refused, mayUseQr: Boolean) {
    when (refusal.reason) {
        RefusalReason.NOT_OPEN -> alertBox(
            Tone.WARN,
            Icons.COMPUTER,
            t("mobile.errors.notOpenTitle"),
            listOfNotNull(refusal.otherVersion?.let(::versionText), t("mobile.errors.notOpenHint")),
        )
        RefusalReason.LOCKED -> {
            val minutes = refusal.lockMinutes
            alertBox(
                Tone.ERROR,
                Icons.CLOCK,
                if (minutes >= 60 && minutes % 60 == 0) t("mobile.errors.lockedHours", "hours" to minutes / 60)
                else t("mobile.errors.tooManyAttempts", "minutes" to minutes),
                if (mayUseQr) listOf(t("mobile.errors.lockedHint")) else emptyList(),
            )
        }
        RefusalReason.ROLE_NOT_ALLOWED -> alertBox(Tone.ERROR, Icons.LOCK, roleText(), listOf(t("mobile.errors.roleHint")))
        RefusalReason.NO_SIGNED_USERNAME -> alertBox(
            Tone.WARN,
            Icons.INFO,
            t("mobile.errors.updateComputer"),
            if (mayUseQr) listOf(t("mobile.errors.updateHint")) else emptyList(),
        )
        // No QR hint: QR does not work either (FR-7 b).
        RefusalReason.OTHER_VERSION -> alertBox(Tone.WARN, Icons.INFO, versionText(refusal.otherVersion))
        else -> alertBox(Tone.ERROR, Icons.ERROR, t("mobile.errors.unexpected"))
    }
}

/** Method b: which computer shows its code (Flow B; FR-10). */
fun Ui.qrListScreen(app: AppController, insets: Pad) {
    column("qrList", pad = insets) {
        subHeader(t("mobile.connect.qrLogin"), app::backToConnect)
        scroll(pad = Pad(16, 18, 16, 16)) {
            text(t("mobile.qr.choose"), 19, 600)
            muted(t("mobile.qr.listHint"), 14).at(top = 6, bottom = 14)
            app.qrMessage?.let { column("message") { qrMessage(it) }.at(bottom = 14) }
            val computers = app.discovery.computers
            when (app.discovery.status) {
                DiscoveryStatus.SEARCHING -> loadingRows()
                DiscoveryStatus.NO_COMPUTER, DiscoveryStatus.OTHER_VERSION -> discoveryProblem(app)
                // Verified computers may exist without one whose role allows the phone: the list is empty all the same.
                else -> if (computers.isEmpty()) {
                    discoveryProblem(app)
                } else {
                    for (computer in computers) computerRow(computer, if (app.requestingQr) null else ({ app.pickComputer(computer) }))
                    button(t("mobile.connect.searchAgain"), app::searchAgain, ButtonLook.PLAIN, Icons.REFRESH)
                        .at(WRAP, gravity = Gravity.CENTER_HORIZONTAL)
                }
            }
        }.at(weight = 1f, height = 0)
    }.at(FILL, FILL)
}

private fun Ui.qrMessage(message: QrListMessage) = when (message) {
    QrListMessage.STALE -> alertBox(Tone.INFO, Icons.REFRESH, t("mobile.qr.stale"))
    QrListMessage.EXPIRED -> alertBox(Tone.WARN, Icons.CLOCK, t("mobile.errors.qrInvalid"), listOf(t("mobile.qr.pickAgain")))
    QrListMessage.CANCELLED_ON_COMPUTER -> alertBox(Tone.WARN, Icons.CLOCK, t("mobile.errors.qrCancelled"))
    QrListMessage.BUSY -> alertBox(Tone.WARN, Icons.CLOCK, t("mobile.errors.qrBusy"))
    QrListMessage.FAILED -> alertBox(Tone.ERROR, Icons.ERROR, t("mobile.errors.unexpected"))
}

/** The colleague's full name first, the Windows hostname under it. */
private fun Ui.computerRow(computer: Computer, action: (() -> Unit)?) {
    val look = Look(colors.card, 14f, border = faded(colors.foreground, 0.16f), touch = faded(colors.foreground, 0.1f))
    row(computer.id, gap = 12, pad = Pad(14, 10), look = look) {
        avatar(computer.fullName, 40, 14)
        column {
            text(computer.fullName, 15, 600, 1.5f)
            row(gap = 6) {
                icon(Icons.COMPUTER, 14, colors.mutedForeground)
                text(computer.hostname, 13, height = 1.6f, color = colors.mutedForeground, lines = 1, latin = true)
            }
        }.at(weight = 1f)
        icon(Icons.NEXT, 24, colors.mutedForeground)
    }.apply { minimumHeight = dp(68) }.tap(action = action).at(bottom = 8)
}

/** Three grey rows while the search runs. */
private fun Ui.loadingRows() = column("loading") {
    fun Ui.bar(width: Int, height: Int) = box("bar", look = Look(colors.muted, 99f)).at(width, height)
    repeat(3) {
        row(gap = 12, pad = Pad(14, 0), look = Look(radius = 14f, border = colors.border)) {
            bar(40, 40)
            column(gap = 8) {
                bar(150, 14)
                bar(110, 12)
            }
        }.at(height = 68, bottom = 8)
    }
}.apply {
    contentDescription = t("mobile.connect.searching")
    isLive(true)
}

/** The camera permission is refused: no computer was asked for a code (AC-16). */
fun Ui.cameraDeniedScreen(app: AppController, insets: Pad) {
    column("denied", pad = insets) {
        subHeader(t("mobile.connect.qrLogin"), app::openQrList)
        scroll(gap = 12, pad = Pad(20), center = true) {
            bigIcon(Icons.NO_CAMERA)
            text(t("mobile.qr.cameraTitle"), 19, 600, center = true)
            text(t("mobile.qr.cameraText"), height = 1.8f, center = true)
            text(t("mobile.qr.cameraAlternative"), height = 1.7f, color = colors.mutedForeground, center = true)
            button(t("mobile.qr.phoneSettings"), app.camera::openPhoneSettings, ButtonLook.FILLED, Icons.SETTINGS, height = 48)
            button(t("mobile.connect.passwordLogin"), app::backToConnect, height = 48)
        }.at(weight = 1f, height = 0)
    }.at(FILL, FILL)
}

/**
 * After a long absence: the session goes on, and its conversation is read again (FR-19). Names nobody but the colleague and the
 * computer.
 */
fun Ui.connectingScreen(app: AppController, insets: Pad) {
    val session = app.session ?: return
    class Wait {
        var isLong = false
    }

    var isLong = false
    val screen = view("connecting", null) { Line(it).apply { orientation = android.widget.LinearLayout.VERTICAL } }.apply {
        isLong = keep {
            Wait().also { wait ->
                memory.onGone = loop.later(10_000) {
                    wait.isLong = true
                    rebuild()
                }
            }
        }.isLong
        padded(Pad(insets.left + 20, insets.top + 20, insets.right + 20, insets.bottom + 16))
    }.at(FILL, FILL)
    Ui(screen).run {
        scroll(gap = 10, pad = Pad(0, 52, 0, 0)) {
            avatar(session.fullName, 56, 22)
            text(session.fullName, 20, 600, 1.5f, center = true)
            row(gap = 8) {
                spinner()
                muted(withHost(session.hostname) { t("mobile.link.connecting", "computer" to it) }, 15, 1.8f)
            }.apply {
                gravity = Gravity.CENTER
                isLive(true)
            }
            if (isLong) {
                val text = withHost(session.hostname) { t("mobile.link.unreachable", "computer" to it) }
                statusLine(text, Tone.WARN, Icons.NO_WIFI, size = 14)
            }
        }.at(weight = 1f, height = 0)
        button(t("mobile.assistant.disconnect"), app::disconnect, icon = Icons.POWER_OFF, height = 48).at(top = 16)
        end()
    }
}
