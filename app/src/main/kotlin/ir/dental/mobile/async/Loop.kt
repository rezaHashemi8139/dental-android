// Suspending code without a coroutines library: everything runs on one thread, the app's main one, and whatever waits goes on
// in a later turn of it, never inside the call that woke it. Nothing is cancelled: whoever waited looks at the state again.
package ir.dental.mobile.async

import java.util.concurrent.Executors
import kotlin.coroutines.Continuation
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.coroutines.resume
import kotlin.coroutines.startCoroutine
import kotlin.coroutines.suspendCoroutine

/** The one thread: the app's main thread, or a test's. */
interface Loop {
    fun post(work: () -> Unit)

    /** Returns what cancels it. */
    fun later(millis: Long, work: () -> Unit): () -> Unit

    /** Something that nobody waited for failed. */
    fun failed(error: Throwable)
}

lateinit var loop: Loop

/** A value that comes later. Only the first outcome counts. */
class Promise<T> {
    private var outcome: Result<T>? = null
    private val waiting = ArrayList<(Result<T>) -> Unit>(1)

    val isDone get() = outcome != null

    fun complete(value: T) = settle(Result.success(value))

    fun fail(error: Throwable) = settle(Result.failure(error))

    fun settle(result: Result<T>) {
        if (outcome != null) return
        outcome = result
        for (next in waiting) loop.post { next(result) }
        waiting.clear()
    }

    fun then(next: (Result<T>) -> Unit) {
        val known = outcome
        if (known == null) waiting += next else loop.post { next(known) }
    }

    suspend fun await(): T = suspendCoroutine { then(it::resumeWith) }

    /** Waits for the end, good or bad. */
    suspend fun settled(): Unit = suspendCoroutine { waiter -> then { waiter.resume(Unit) } }

    /** Whether it is done within [millis]. */
    suspend fun within(millis: Long): Boolean {
        if (isDone) return true
        if (millis <= 0) return false
        val first = Promise<Boolean>()
        val cancel = loop.later(millis) { first.complete(false) }
        then { first.complete(true) }
        return first.await().also { cancel() }
    }
}

/** Starts [work] now; it runs until it first waits before this returns. */
fun <T> async(work: suspend () -> T): Promise<T> {
    val promise = Promise<T>()
    work.startCoroutine(Continuation(EmptyCoroutineContext) { promise.settle(it) })
    return promise
}

/** As [async], for what nobody waits for. */
fun launch(work: suspend () -> Unit) =
    work.startCoroutine(Continuation(EmptyCoroutineContext) { it.exceptionOrNull()?.let(loop::failed) })

suspend fun delay(millis: Long): Unit = suspendCoroutine { loop.later(millis) { it.resume(Unit) } }

private val threads = Executors.newCachedThreadPool { Thread(it).apply { isDaemon = true } }

/** Runs [work], which may block, on another thread. */
suspend fun <T> inBackground(work: () -> T): T {
    val promise = Promise<T>()
    val home = loop
    threads.execute {
        val result = runCatching(work)
        home.post { promise.settle(result) }
    }
    return promise.await()
}

/** Does one thing after the other, whatever became of the one before. */
class InOrder {
    private var last: Promise<*>? = null

    fun <T> run(work: suspend () -> T): Promise<T> {
        val before = last
        return async {
            before?.settled()
            work()
        }.also { last = it }
    }

    suspend fun settled() {
        last?.settled()
    }
}

/** Hands events to one listener, each in a turn of its own. What comes before it listens waits for it. */
class Events<T> {
    private var listener: ((T) -> Unit)? = null
    private var early: ArrayList<T>? = ArrayList()

    fun add(event: T) {
        val waiting = early
        if (waiting != null) waiting += event else loop.post { listener?.invoke(event) }
    }

    fun listen(next: (T) -> Unit) {
        listener = next
        val waiting = early ?: return
        early = null
        waiting.forEach(::add)
    }

    fun cancel() {
        early = null
        listener = null
    }
}
