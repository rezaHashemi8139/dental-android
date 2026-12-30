package ir.dental.mobile.async

/** State that tells who shows it when it changed. */
open class Notifier {
    private var listeners = emptyList<() -> Unit>()

    /** Returns what ends it. */
    fun listen(listener: () -> Unit): () -> Unit {
        listeners = listeners + listener
        return { listeners = listeners - listener }
    }

    fun changed() = listeners.forEach { it() }
}

/** A text that is being typed. */
class Draft : Notifier() {
    var text = ""
        set(value) {
            if (field == value) return
            field = value
            changed()
        }
}

/** For calls whose failure leaves nothing to tell. The error's text is not printed, as it could hold content. */
inline fun quietly(work: () -> Unit) {
    try {
        work()
    } catch (_: Exception) {
    }
}
