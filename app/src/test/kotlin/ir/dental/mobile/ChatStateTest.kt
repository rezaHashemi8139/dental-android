package ir.dental.mobile

import ir.dental.mobile.assistant.*
import ir.dental.mobile.bridge.*
import org.junit.Assert.*
import org.junit.Test

private val patient = PatientView(id = "p", firstName = "Test", lastName = "Patient")
private val confirm = ConfirmCard(token = "t", action = CardAction.CREATE, patient = patient)
private val done = DoneCard(CardAction.CREATE, patient, SlotView(at = 5), undoToken = "u", undoUntil = 4)

private fun after(vararg events: AssistantEvent) = events.fold(ChatState.EMPTY) { state, event -> state.apply(event, at = 1) }

class ChatStateTest {
    private fun ChatState.card(index: Int) = (items[index] as CardLine).card

    @Test
    fun `a result takes the place of the confirmation of the same call`() {
        val state = after(SentEvent("book"), CardEvent("c1", confirm), TextEvent("ready"), CardEvent("c1", done))
        assertEquals(3, state.items.size)
        assertSame(done, state.card(1))
    }

    @Test
    fun `cards of other calls, and of an undo, are added`() {
        val undone = CardEvent(UNDO_CALL_ID, CancelledCard(CardAction.UNDO))
        assertEquals(4, after(CardEvent("c1", confirm), CardEvent("c2", confirm), undone, undone).items.size)
    }

    @Test
    fun `a spent undo takes the button off its card only`() {
        val state = after(CardEvent("c1", done), CardEvent("c2", confirm)).spendUndo("u")
        assertNull((state.card(0) as DoneCard).undoToken)
        assertSame(confirm, state.card(1))
        assertSame(done, after(CardEvent("c1", done)).spendUndo("other").card(0))
        val money = AmountText("5", "five")
        val recorded = PaymentRecordedCard(patient, money, "card", paidAt = 1, undoToken = "p")
        assertNull((after(CardEvent("c1", recorded)).spendUndo("p").card(0) as PaymentRecordedCard).undoToken)
    }

    @Test
    fun `the running tool shows until a text, a notice or the end of the turn`() {
        val running = after(WorkingEvent("check_time"))
        assertEquals("check_time", running.working)
        assertNull(running.apply(TextEvent("done")).working)
        assertNull(running.apply(NoticeEvent("assistant.status.stopped")).working)
        assertNull(running.idle().working)
        assertEquals(running.items, running.idle().items)
    }

    @Test
    fun `only the latest line offers a retry`() {
        val failed = after(NoticeEvent("assistant.reasons.unreachable", retry = true))
        assertTrue(failed.retryOffered)
        assertFalse(failed.apply(SentEvent("again")).retryOffered)
        assertFalse(after(NoticeEvent("assistant.status.stopped")).retryOffered)
    }

    @Test
    fun `a stored conversation shows its texts and what became of its cards`() {
        val state = ChatState.of(
            ConversationView(
                "a",
                part = HistoryPart(
                    listOf(
                        HistoryText(fromColleague = true, text = "book", at = 1),
                        HistoryCard("create_appointment", "succeeded"),
                        HistoryText(fromColleague = false, text = "done"),
                    ),
                ),
            ),
        )
        assertEquals(listOf(UserLine::class, PastCardLine::class, AssistantLine::class), state.items.map { it::class })
        assertEquals(4, state.apply(TextEvent("more")).items.map { it.id }.toSet().size)
    }

    @Test
    fun `earlier messages go before what is shown and keep its lines`() {
        val part = HistoryPart(listOf(HistoryText(fromColleague = true, text = "c")), from = 3, more = true)
        val state = ChatState.of(ConversationView("a", part = part, live = listOf(TextEvent("d"))))
        val older = state.withOlder(
            HistoryPart(listOf(HistoryText(fromColleague = true, text = "a"), HistoryText(fromColleague = false, text = "b"))),
        )
        assertEquals(3 to true, state.from to state.more)
        assertEquals(1 to false, older.from to older.more)
        assertEquals(state.items, older.items.drop(2))
        assertEquals(4, older.items.map { it.id }.toSet().size)
    }

    @Test
    fun `a card waits only where its buttons are`() {
        fun chat(state: ConversationState) = ChatState.of(ConversationView("a", state, live = listOf(CardEvent("c1", confirm))))
        assertTrue(chat(ConversationState.OPEN).cardWaits)
        assertFalse(chat(ConversationState.BUSY).cardWaits)
        assertFalse(chat(ConversationState.OPEN).apply(CardEvent("c1", done)).cardWaits)
        assertTrue(chat(ConversationState.GONE).isEmpty)
    }

    @Test
    fun `a chooser waits until its turn goes on, whatever comes next`() {
        val chooser = CardEvent("c1", ChooserCard(emptyList(), "n"))
        val waiting = after(WorkingEvent("search_patients"), chooser)
        assertTrue(waiting.cardWaits)
        assertTrue(waiting.apply(CardEvent(UNDO_CALL_ID, CancelledCard(CardAction.UNDO))).cardWaits)
        for (next in listOf(
            TextEvent("ready"),
            WorkingEvent("check_time"),
            NoticeEvent("assistant.status.stopped"),
            SentEvent("another"),
            CardEvent("c2", TooManyCard),
        )) assertFalse("$next", waiting.apply(next).cardWaits)
        assertEquals(2, waiting.apply(CardEvent("c1", NotFoundCard())).items.size)
        assertTrue(waiting.apply(TextEvent("ready")).apply(chooser).cardWaits)
    }

    @Test
    fun `an ended conversation stays ended`() {
        assertTrue(after(ConversationEndedEvent, TextEvent("late")).ended)
    }
}
