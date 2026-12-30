package ir.dental.mobile.link

import ir.dental.mobile.support.*
import org.junit.Assert.*
import org.junit.Test

private fun of(account: String?) = PeerCertificate(ByteArray(32), account = account)

class KnownComputersTest {
    private val one = of("one")
    private val two = of("two")

    @Test
    fun `a key is kept for its own computer and colleague, also after a restart`() = test {
        val phone = MemoryKeys()
        val known = KnownComputers(phone)
        assertNull(known.keyFor(one))
        known.remember(one, "a")
        known.remember(two, "b")
        known.remember(one, "c")
        assertEquals("a read right after a login sees its key", "c", known.keyFor(one))
        val restarted = KnownComputers(phone)
        assertEquals(listOf("c", "b"), listOf(restarted.keyFor(one), restarted.keyFor(two)))

        // Refused with the key of before: the newer one stays.
        restarted.forget(one, "a")
        assertEquals("c", restarted.keyFor(one))
        restarted.forget(one, "c")
        assertNull(restarted.keyFor(one))
        assertNull(KnownComputers(phone).keyFor(one))
        assertEquals("b", KnownComputers(phone).keyFor(two))
    }

    @Test
    fun `a certificate without ids is known to nobody`() = test {
        val phone = MemoryKeys()
        val known = KnownComputers(phone)
        known.remember(of(null), "a")
        assertNull(known.keyFor(of(null)))
        assertNull(phone.kept)
    }

    @Test
    fun `the oldest keys go first`() = test {
        val phone = MemoryKeys()
        val known = KnownComputers(phone)
        for (i in 0 until 40) known.remember(of("$i"), "k$i")
        assertEquals(listOf(null, "k8"), listOf(known.keyFor(of("7")), known.keyFor(of("8"))))
        assertEquals(32, Json.parse(phone.kept!!).keys.size)
    }

    @Test
    fun `what the phone cannot read or keep only costs a login`() = test {
        for (text in listOf("", "x", "[]", "{\"one\": 1}")) {
            assertNull(KnownComputers(MemoryKeys().apply { kept = text.toByteArray() }).keyFor(one))
        }
        val known = KnownComputers(MemoryKeys().apply { broken = true })
        known.remember(one, "a")
        assertEquals("a", known.keyFor(one))
    }

    @Test
    fun `the phone describes itself the same way each time, without the id Android gave`() = test {
        repeat(2) { assertJson(testPhone, KnownComputers(MemoryKeys()).phone()) }
        class Phone(val facts: Device) : MemoryKeys() {
            override fun device() = facts
        }
        val nothing = Json("id" to null, "name" to "", "model" to "")
        assertJson(nothing, KnownComputers(MemoryKeys().apply { broken = true }).phone())
        assertJson(nothing, KnownComputers(Phone(Device("", null, null))).phone())
        assertJson(
            Json("id" to null, "name" to "گ".repeat(64), "model" to "😀".repeat(64)),
            KnownComputers(Phone(Device(null, "  " + "گ".repeat(100), "😀".repeat(70)))).phone(),
        )
    }

    @Test
    fun `only 32 bytes in hex are a key`() {
        assertTrue(isPhoneKey("0f".repeat(32)))
        for (text in listOf("", "0f".repeat(31), "0F".repeat(32), "0f".repeat(32) + "\n")) assertFalse(isPhoneKey(text))
    }
}
