package ir.dental.mobile

import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.async
import ir.dental.mobile.bridge.*
import ir.dental.mobile.files.*
import ir.dental.mobile.support.*
import ir.dental.mobile.update.Updates
import org.junit.Assert.*
import org.junit.Test

class FilesTest {
    @Test
    fun `a name from another device is the name of one file`() {
        for ((from, to) in listOf(
            "عکس می\u200cآید.jpg" to "عکس می\u200cآید.jpg",
            "C:\\temp\\..\\a.pdf" to "C__temp_.._a.pdf",
            "../../etc/passwd" to ".._.._etc_passwd",
            "photo\u202Egpj.exe" to "photogpj.exe",
            "a\nb.txt. " to "ab.txt",
            " .. " to "file",
            "" to "file",
        )) assertEquals(to, fileName(from))
        val long = fileName("ن".repeat(300) + ".pdf")
        assertEquals(120, long.length)
        assertTrue(long.endsWith(".pdf"))
        for (name in listOf("setup.exe", "App.APK", "a.jpg.exe", "a.exe. .", "x.e\u202Exe", ".bat")) assertTrue(name, isProgram(name))
        for (name in listOf("photo.jpg", "exe", "setup.exe.zip", "scan.dcm", "")) assertFalse(name, isProgram(name))
    }

    private class Scene(val bridge: ManualBridge, val phone: FakeFiles, val app: AppController) {
        val files get() = app.files
        val awake get() = phone.awake

        suspend fun offer(name: String = "a.pdf") {
            bridge.sessionEvents.add(FileOffered(1, name, 10))
            settle()
        }
    }

    private fun scene(work: suspend Scene.() -> Unit) = test {
        val bridge = ManualBridge()
        val phone = FakeFiles()
        val app = AppController(bridge, FakeCamera(), phone, FakeMedia(), Updates(null) { 0 }, clock = { 0 })
        bridge.loginAnswer.complete(Connected(bridge.newSession()))
        app.login("a", "b").await()
        bridge.calls.clear()
        Scene(bridge, phone, app).work()
    }

    @Test
    fun `sends a picked file and closes it`() = scene {
        files.send()
        assertNull("nothing was picked", files.outgoing)
        assertTrue(bridge.calls.isEmpty())

        val picked = FakePicked("a.pdf", 10).also { phone.picked = it }
        val sending = async { files.send() }
        settle()
        assertEquals(listOf("sendFile a.pdf 10"), bridge.calls)
        val transfer = files.outgoing!!
        assertEquals(TransferStep.WAITING, transfer.step)
        assertTrue(awake && files.isSending)
        files.send()
        assertEquals("one at a time", 1, bridge.calls.size)
        bridge.fileAccepted()
        bridge.fileProgress(5)
        assertEquals(TransferStep.MOVING to 0.5, transfer.step to transfer.share)
        bridge.sendAnswer.complete(Unit)
        sending.await()
        assertEquals(TransferStep.DONE, transfer.step)
        assertTrue(picked.closed && !awake)
        files.dismiss(transfer)
        assertNull(files.outgoing)
    }

    @Test
    fun `shows why a file was not sent, and nothing after «لغو»`() = scene {
        val program = FakePicked("a.apk", 1).also { phone.picked = it }
        files.send()
        assertEquals("mobile.files.program", files.outgoing!!.failure!!.key)
        assertTrue(bridge.calls.isEmpty() && program.closed)

        phone.picked = FakePicked("a.pdf", 1)
        bridge.sendAnswer.fail(BridgeFailure("mobile.files.declined"))
        files.send()
        assertEquals("mobile.files.declined", files.outgoing!!.failure!!.key)

        bridge.sendAnswer = Promise()
        val sending = async { files.send() }
        settle()
        files.dismiss(files.outgoing!!)
        assertEquals("stopSending", bridge.calls.last())
        bridge.sendAnswer.fail(BridgeFailure.stopped)
        sending.await()
        assertNull(files.outgoing)
    }

    @Test
    fun `takes a file only to a place the colleague chose`() = scene {
        offer("../a.pdf")
        assertEquals(1L, files.offer!!.file)
        files.save()
        assertEquals(listOf(".._a.pdf"), phone.names)
        assertNotNull(files.offer)
        assertTrue(bridge.calls.isEmpty())

        phone.target = MemoryTarget()
        val saving = async { files.save() }
        settle()
        assertEquals(listOf("takeFile 1"), bridge.calls)
        assertNull(files.offer)
        assertTrue(awake)
        bridge.fileProgress(10)
        bridge.takeAnswer.complete(Unit)
        saving.await()
        assertEquals(TransferStep.DONE, files.incoming!!.step)
        assertFalse(awake)
    }

    @Test
    fun `an offer that ends while the place is chosen leaves no empty file`() = scene {
        offer()
        val target = MemoryTarget().also { phone.target = it }
        val choosing = Promise<Unit>().also { phone.choosing = it }
        val saving = async { files.save() }
        bridge.sessionEvents.add(FileOfferEnded(1, BridgeFailure("mobile.files.broken")))
        settle()
        assertNull(files.offer)
        assertEquals("mobile.files.broken", files.incoming!!.failure!!.key)
        choosing.complete(Unit)
        saving.await()
        assertTrue(target.discarded)
        assertTrue(bridge.calls.isEmpty())
    }

    @Test
    fun `a file is declined, and a program is not even asked about`() = scene {
        offer()
        files.decline()
        assertNull(files.offer)
        assertEquals(listOf("declineFile 1"), bridge.calls)
        offer("a.exe")
        assertNull(files.offer)
        assertEquals("mobile.files.program", files.incoming!!.failure!!.key)
        assertEquals(2, bridge.calls.size)
    }

    @Test
    fun `everything goes with the session`() = scene {
        phone.picked = FakePicked("a.pdf", 1)
        val sending = async { files.send() }
        offer()
        bridge.sessionEvents.add(SessionEnded(EndReason.BY_COMPUTER))
        settle()
        assertNull(files.outgoing)
        assertNull(files.offer)
        assertEquals(false to 1, files.isSending to phone.resets)
        bridge.sendAnswer.fail(BridgeFailure.unexpected)
        sending.await()
        assertNull(files.outgoing)
    }
}
