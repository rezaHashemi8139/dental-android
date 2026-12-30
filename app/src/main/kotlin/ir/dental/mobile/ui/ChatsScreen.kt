package ir.dental.mobile.ui

import android.animation.ObjectAnimator
import android.animation.ValueAnimator
import android.view.Gravity
import android.view.View
import ir.dental.mobile.AppController
import ir.dental.mobile.bridge.ListedConversation
import ir.dental.mobile.format.shortly
import ir.dental.mobile.format.t
import ir.dental.mobile.format.textOf

/** «گفت‌وگوهای من»: the colleague's own conversations on the computer (FR-32 to FR-34). */
fun Ui.chatsScreen(app: AppController, insets: Pad) {
    val chats = app.chats
    val isEmpty = chats.items.isEmpty()
    box("chats") {
        column("list", pad = insets) {
            subHeader(t("mobile.chats.title"), app::closeChats) {
                if (!isEmpty || chats.loading || chats.failed) newButton(app)
            }
            notice(app)
            box("body") {
                when {
                    !isEmpty -> rows(app)
                    chats.failed -> scroll("failed", pad = Pad(12, 10, 12, 12)) {
                        alertBox(Tone.ERROR, Icons.ERROR, t("mobile.chats.loadFailed")) {
                            button(t("assistant.retry"), if (app.reconnecting) null else app::loadChats, icon = Icons.REFRESH).at(WRAP)
                        }
                    }
                    chats.loading || app.reconnecting -> skeleton()
                    else -> scroll("empty", gap = 14, pad = Pad(24, 16, 24, 80), center = true) {
                        bigIcon(Icons.CHATS)
                        text(t("assistant.noConversations"), 16, 500, center = true)
                        newButton(app, ButtonLook.FILLED)
                    }
                }
            }.at(height = 0, weight = 1f)
        }.at(FILL, FILL).covered(app.deleting != null || app.leaving != null)
        app.deleting?.let { deleteQuestion(app, it, insets) }
        if (app.leaving != null) leaveQuestion(app, insets)
    }.at(FILL, FILL)
}

/** What happened to the last tap, or why no conversation can be opened now. */
private fun Ui.notice(app: AppController) {
    val notice = app.chatsNotice
    val (tone, icon) = when {
        notice == null && app.reconnecting -> Tone.WARN to Icons.NO_WIFI
        notice == null -> if (app.running) Tone.INFO to 0 else return
        else -> when (notice.key) {
            "mobile.chats.gone" -> Tone.INFO to Icons.INFO
            "mobile.chats.deleteUnknown" -> Tone.WARN to Icons.NO_WIFI
            "assistant.errors.deleteWhileRunning", "mobile.chats.waitForTurn" -> Tone.WARN to Icons.WARNING
            else -> Tone.ERROR to Icons.ERROR
        }
    }
    val text = notice?.let(::textOf) ?: t(if (app.reconnecting) "mobile.assistant.reconnectLine" else "mobile.chats.waitForTurn")
    column("notice", pad = Pad(12, 10, 12, 2)) {
        statusLine(text, tone, icon) {
            if (app.running && (notice != null || !app.reconnecting)) stopButton(if (app.reconnecting) null else app::stop)
        }
    }
}

private fun Ui.newButton(app: AppController, look: ButtonLook = ButtonLook.OUTLINED) = button(
    t("assistant.newConversation"),
    if (app.canLeave) app::newConversation else null,
    look,
    Icons.NEW_CHAT,
    size = if (look == ButtonLook.FILLED) 15 else 14,
    pad = if (look == ButtonLook.FILLED) Pad(24, 6, 16, 6) else Pad(10, 4),
    key = "new",
).at(WRAP)

private fun Ui.rows(app: AppController) {
    val chats = app.chats
    val scroll = scroll("rows") {
        row("where", gap = 8, pad = Pad(16, 6, 16, 4), center = false) {
            icon(Icons.COMPUTER, 13, colors.mutedForeground).at(top = 3)
            muted(withHost(app.session?.hostname.orEmpty()) { t("mobile.chats.where", "computer" to it) }, 11, 1.6f).at(weight = 1f)
        }
        chats.items.forEachIndexed { index, chat -> chatRow(app, chat, isFirst = index == 0) }
        when {
            chats.failed -> column("end", pad = Pad(12)) {
                statusLine(t("mobile.chats.loadFailed"), Tone.ERROR, Icons.ERROR) {
                    button(t("assistant.retry"), if (app.reconnecting) null else app::loadMoreChats)
                }
            }
            chats.more && !app.reconnecting -> box("more") {
                spinner().named(t("mobile.chats.reading")).at(16, 16, gravity = Gravity.CENTER)
            }.at(height = 56)
            else -> space(16)
        }
    }.at(FILL, FILL)
    // The next page is read a little before the end is in sight.
    fun readOn() {
        val content = scroll.getChildAt(0) ?: return
        if (!app.chats.failed && scroll.height > 0 && content.height - scroll.scrollY < scroll.height * 2) app.loadMoreChats()
    }
    if (scroll.memory.state == null) {
        scroll.memory.state = scroll
        scroll.setOnScrollChangeListener { _, _, _, _, _ -> readOn() }
        scroll.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ -> view.post { readOn() } }
    }
}

private fun Ui.chatRow(app: AppController, chat: ListedConversation, isFirst: Boolean) {
    val isCurrent = chat.id == app.chat.conversation
    val isOpen = app.canLeave
    val quiet = if (isCurrent) faded(colors.foreground, 0.74f) else colors.mutedForeground
    val title = chat.title.ifEmpty { t("assistant.untitled") }
    val look = Look(
        if (isCurrent) faded(colors.primary, 0.12f) else 0,
        border = if (isFirst) 0 else colors.border,
        side = Gravity.TOP,
    )
    row(chat.id, gap = 8, pad = Pad(8, 0), look = look) {
        column("open", gap = 1, pad = Pad(8), look = Look(radius = 10f, touch = faded(colors.foreground, 0.1f))) {
            // Muted, not faded: a row that cannot be opened now stays readable.
            text(title, 15, 500, 1.6f, if (isOpen) colors.foreground else colors.mutedForeground, lines = 1)
            row(gap = 8) {
                text(shortly(chat.updatedAt), 13, height = 1.6f, color = quiet)
                if (isCurrent) {
                    box("current", pad = Pad(8, 2), look = Look(BRAND_END, 99f)) {
                        text(t("mobile.chats.current"), 12, 500, 1.5f, ON_BRAND)
                    }
                }
            }
        }.apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(66)
            isSelected = isCurrent
        }.tap(action = if (isOpen) ({ app.openChat(chat) }) else null).at(weight = 1f)
        iconButton(
            Icons.DELETE,
            "${t("assistant.deleteConversation")}: $title",
            if (app.reconnecting) null else ({ app.askDelete(chat) }),
            20,
            48,
            quiet,
        )
    }
}

/** Grey rows while the first page is read. */
private fun Ui.skeleton() = column("skeleton", pad = Pad(0, 12, 0, 0)) {
    val width = context.resources.configuration.screenWidthDp - 32
    fun Ui.bar(share: Float, height: Int) =
        box("bar", look = Look(colors.muted, 8f)).at((width * share).toInt(), height)
    for (share in floatArrayOf(0.72f, 0.88f, 0.60f, 0.80f, 0.54f, 0.76f, 0.66f)) {
        column(gap = 10, pad = Pad(16)) {
            bar(share, 14)
            bar(0.22f, 11)
        }
    }
}.apply {
    contentDescription = t("mobile.chats.reading")
    isLive(true)
    if (memory.onGone == null && ValueAnimator.areAnimatorsEnabled()) {
        memory.onGone = ObjectAnimator.ofFloat(this, View.ALPHA, 1f, 0.35f).run {
            duration = 700
            repeatMode = ValueAnimator.REVERSE
            repeatCount = ValueAnimator.INFINITE
            start()
            ::cancel
        }
    }
}.at(FILL, FILL)

private fun Ui.deleteQuestion(app: AppController, chosen: ListedConversation, insets: Pad) {
    val title = chosen.title.ifEmpty { t("assistant.untitled") }
    val isLong = title.codePointCount(0, title.length) > 60
    val short = if (isLong) title.substring(0, title.offsetByCodePoints(0, 60)) + "…" else title
    question(
        t("assistant.deleteConversation"),
        t("payments.deleteDialog.confirm"),
        if (app.reconnecting) null else app::deleteChat,
        app::keepChat,
        insets,
        danger = true,
        working = app.deletingNow,
    ) {
        text(t("assistant.deleteDialog.description", "title" to short), 15, height = 1.85f)
        if (chosen.id == app.chat.conversation && app.chat.cardWaits) {
            statusLine(t("assistant.deleteDialog.waitingCard"), Tone.WARN, Icons.WARNING, "waiting")
        }
        if (app.reconnecting) statusLine(t("mobile.assistant.reconnectLine"), Tone.WARN, Icons.NO_WIFI, "reconnecting")
    }
}
