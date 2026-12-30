// The conversation as a list of lines, built from the bridge's events (port of the desktop's src/lib/assistant-chat.ts). No I/O,
// so it is unit-tested.
package ir.dental.mobile.assistant

import ir.dental.mobile.bridge.*

sealed class ChatItem(val id: Int)

class UserLine(
    id: Int,
    val text: String,
    val at: Long? = null,
    /** How many photos came with it. */
    val photos: Int = 0,
    /**
     * The photos themselves, while this conversation stays in memory. Empty in one read from the computer, which keeps only
     * their number.
     */
    val pictures: List<ByteArray> = emptyList(),
) : ChatItem(id)

class AssistantLine(id: Int, val text: String) : ChatItem(id)

class CardLine(id: Int, val callId: String, val card: AssistantCard) : ChatItem(id)

class NoticeLine(id: Int, val key: String, val retry: Boolean = false) : ChatItem(id)

/** A tool the turn ran, kept as a step line. */
class StepLine(id: Int, val tool: String) : ChatItem(id)

/** A card of a stored conversation: its tool and outcome, not its details. */
class PastCardLine(id: Int, val tool: String, val outcome: String) : ChatItem(id)

/** Never changes: every method gives another one. Lines that stay the same are the same objects. */
class ChatState private constructor(
    /** Its id on the computer; null until something is written in it. */
    val conversation: String? = null,
    val items: List<ChatItem> = emptyList(),
    /** The number of the first message in [items], and whether the computer has earlier ones. */
    val from: Int = 1,
    val more: Boolean = false,
    /** The tool being run while a turn runs. */
    val working: String? = null,
    val state: ConversationState = ConversationState.OPEN,
    private val nextId: Int = 1,
) {
    val isEmpty get() = items.isEmpty()
    val ended get() = state == ConversationState.ENDED

    /** Only to read: its turn or card is on the computer. */
    val busy get() = state == ConversationState.BUSY

    /** A card waits for a button here, which is void once another conversation is opened. */
    val cardWaits
        get() = !busy && items.any {
            val card = (it as? CardLine)?.card
            card is ConfirmCard || card is ChooserCard && !card.answered || card is PaymentConfirmCard || card is PaymentAmountCard
        }

    /** Only the latest line can offer a retry. */
    val retryOffered get() = (items.lastOrNull() as? NoticeLine)?.retry == true

    private fun with(
        items: List<ChatItem> = this.items,
        working: String? = this.working,
        state: ConversationState = this.state,
        nextId: Int = this.nextId + 1,
    ) = ChatState(conversation, items, from, more, working, state, nextId)

    /** With the stored messages before [items]. */
    fun withOlder(part: HistoryPart): ChatState {
        var id = nextId
        val older = part.messages.map {
            when (it) {
                is HistoryText -> if (it.fromColleague) UserLine(id++, it.text, it.at, it.photos) else AssistantLine(id++, it.text)
                is HistoryCard -> PastCardLine(id++, it.tool, it.outcome)
            }
        }
        return ChatState(conversation, older + items, part.from, part.more, working, state, id)
    }

    /** Applies one event that arrived at [at]: a card replaces the earlier card of the same call (a confirmation becoming done). */
    fun apply(event: AssistantEvent, at: Long? = null): ChatState {
        val id = nextId
        val items = if (goesOn(event)) choosersAnswered() else items
        return when (event) {
            is SentEvent -> with(items + UserLine(id, event.text, at, event.photos))
            is TextEvent -> with(items + AssistantLine(id, event.text), working = null)
            is WorkingEvent -> with(items + StepLine(id, event.tool), working = event.tool)
            is NoticeEvent -> with(items + NoticeLine(id, event.key, event.retry), working = null)
            is ConversationEndedEvent -> with(working = null, state = ConversationState.ENDED)
            is CardEvent -> with(placeCard(items, CardLine(id, event.callId, event.card)))
            is UnknownEvent -> this
        }
    }

    /** Shows [pictures] in the message they were just sent with, the latest one of the colleague. */
    fun withPictures(pictures: List<ByteArray>): ChatState {
        val line = items.lastOrNull { it is UserLine } as UserLine? ?: return this
        if (pictures.isEmpty() || line.photos != pictures.size) return this
        return with(replacing(line, UserLine(line.id, line.text, line.at, line.photos, pictures)), nextId = nextId)
    }

    private fun replacing(old: ChatItem, new: ChatItem) = items.map { if (it === old) new else it }

    /** The computer waits at a chooser, so whatever its turn says next means it was answered. An undo is no part of the turn. */
    private fun goesOn(event: AssistantEvent) = when (event) {
        is SentEvent, is TextEvent, is WorkingEvent, is NoticeEvent -> true
        is CardEvent -> event.callId != UNDO_CALL_ID
        is ConversationEndedEvent, is UnknownEvent -> false
    }

    private fun choosersAnswered() = items.map {
        val card = (it as? CardLine)?.card
        if (card is ChooserCard && !card.answered) CardLine(it.id, it.callId, card.asAnswered()) else it
    }

    private fun placeCard(items: List<ChatItem>, line: CardLine): List<ChatItem> {
        val earlier = if (line.callId == UNDO_CALL_ID) null else items.find { it is CardLine && it.callId == line.callId }
        return if (earlier == null) items + line else items.map { if (it === earlier) line else it }
    }

    /** After an undo went through, its card no longer offers Undo (the computer refuses a second one). */
    fun spendUndo(token: String) = with(
        items.map {
            val card = (it as? CardLine)?.card
            when {
                card is DoneCard && card.undoToken == token -> CardLine(it.id, it.callId, card.withoutUndo())
                card is PaymentRecordedCard && card.undoToken == token -> CardLine(it.id, it.callId, card.withoutUndo())
                else -> it
            }
        },
    )

    /** The turn stopped or failed: no tool is running any more. */
    fun idle() = with(working = null)

    companion object {
        val EMPTY = ChatState()

        /** What the computer sent to be shown; null for an empty new conversation. */
        fun of(view: ConversationView?): ChatState {
            if (view == null || view.state == ConversationState.GONE) return EMPTY
            val stored = ChatState(conversation = view.id, state = view.state).withOlder(view.part)
            return view.live.fold(stored) { state, event -> state.apply(event) }
        }
    }
}

/** The colleague's conversations as far as they are read (FR-32); held only while the list is on screen. */
class ChatList(
    val items: List<ListedConversation> = emptyList(),
    /** There are older ones. */
    val more: Boolean = false,
    /** A page is being read: the first one while [items] is empty. */
    val loading: Boolean = false,
    /** The last page could not be read. */
    val failed: Boolean = false,
) {
    fun asLoading() = ChatList(items, more, loading = true)

    fun asFailed() = ChatList(items, more, failed = true)

    /** With the page after the last row. One written to since then moved to the top and is listed already. */
    fun withNext(page: ConversationPage): ChatList {
        val known = items.mapTo(HashSet()) { it.id }
        return ChatList(items + page.items.filter { it.id !in known }, page.more)
    }

    fun without(id: String) = ChatList(items.filter { it.id != id }, more, loading, failed)

    companion object {
        val EMPTY = ChatList()
    }
}
