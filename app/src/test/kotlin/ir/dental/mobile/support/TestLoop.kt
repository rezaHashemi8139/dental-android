package ir.dental.mobile.support

import ir.dental.mobile.async.Loop
import ir.dental.mobile.async.async
import ir.dental.mobile.async.loop
import java.util.concurrent.DelayQueue
import java.util.concurrent.Delayed
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

private val counter = AtomicLong()

private class Turn(val at: Long, val work: () -> Unit) : Delayed {
    private val number = counter.getAndIncrement()

    override fun getDelay(unit: TimeUnit) = unit.convert(at - System.nanoTime(), TimeUnit.NANOSECONDS)

    override fun compareTo(other: Delayed): Int {
        other as Turn
        val order = at.compareTo(other.at)
        return if (order != 0) order else number.compareTo(other.number)
    }
}

/** The app's main thread, played by the thread of the test. */
private class TestLoop : Loop {
    val turns = DelayQueue<Turn>()
    var failure: Throwable? = null

    override fun post(work: () -> Unit) {
        turns += Turn(System.nanoTime(), work)
    }

    override fun later(millis: Long, work: () -> Unit): () -> Unit {
        val turn = Turn(System.nanoTime() + millis * 1_000_000, work)
        turns += turn
        return { turns -= turn }
    }

    override fun failed(error: Throwable) {
        failure = failure ?: error
    }
}

/** What a test leaves behind, undone in the opposite order. */
class Cleanup {
    private val work = ArrayList<suspend () -> Unit>()

    fun after(undo: suspend () -> Unit) {
        work += undo
    }

    suspend fun run() = work.asReversed().forEach { it() }
}

/** Runs suspending code as a test. What fails unheard fails the test too. */
fun test(limit: Long = 60_000, work: suspend Cleanup.() -> Unit) {
    val own = TestLoop()
    loop = own
    val cleanup = Cleanup()
    val end = System.nanoTime() + limit * 1_000_000
    fun <T> finish(work: suspend () -> T): Result<T> {
        val done = async(work)
        var result: Result<T>? = null
        done.then { result = it }
        while (true) {
            result?.let { return it }
            val turn = own.turns.poll(end - System.nanoTime(), TimeUnit.NANOSECONDS) ?: return Result.failure(AssertionError("too slow"))
            turn.work()
        }
    }
    val result = finish { cleanup.work() }
    val cleaned = finish { cleanup.run() }
    result.getOrThrow()
    own.failure?.let { throw it }
    cleaned.getOrThrow()
}
