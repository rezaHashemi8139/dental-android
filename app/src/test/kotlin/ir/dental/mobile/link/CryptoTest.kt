package ir.dental.mobile.link

import ir.dental.mobile.support.*
import org.junit.Assert.*
import org.junit.Test

// The fixed vectors of the desktop (dental-desktop src-tauri/src/protocol_vectors.rs), made by its Rust code. Both sides of a
// link must give the same bytes, so a change here is a change of the protocol.

private fun publicOf(secret: Int) = KeyPair(all(secret)).public

private fun refused(why: String = "", work: () -> Any?) {
    assertThrows(why, LinkRefused::class.java) { work() }
}

private fun ByteArray.changedAt(index: Int) = clone().also { it[index] = (it[index].toInt() xor 1).toByte() }

class CryptoTest {
    @Test
    fun `key agreement`() {
        val pair = KeyPair(all(5))
        assertEquals("50a61409b1ddd0325e9b16b700e719e9772c07000b1bd7786e907c653d20495d", hex(pair.public))
        assertEquals("edfa360a9633ca9b6fe655be8849389323ae3a3444866567f463c8e2c80bbb5a", hex(pair.agree(publicOf(6))))
        assertEquals("321284bf5f0c1019f64cc3217db73606", keyFingerprint(pair.public))
    }

    @Test
    fun `a low-order key is refused`() {
        val pair = KeyPair()
        for (point in listOf(
            all(0),
            all(0).also { it[0] = 1 },
            unhex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800"),
            unhex("5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157"),
            unhex("ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"),
            unhex("edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"),
            unhex("eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"),
            // The same ones with the bit that X25519 ignores.
            all(0).also { it[31] = 0x80.toByte() },
            unhex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b880"),
            all(1, 31),
            all(1, 33),
        )) refused(hex(point)) { pair.agree(point) }
    }

    @Test
    fun `every key pair is another one`() {
        val keys = List(200) { hex(KeyPair().public) }
        assertEquals(200, keys.toSet().size)
    }

    @Test
    fun `channel keys`() {
        val keys = channelKeys(all(1, 64), all(2), "dental/phone/v1/channel".toByteArray())
        assertEquals("ab66bfb36183a3f510b3494c4fb51476fc433c2505f5e76f657e2bda46ff3e0d", hex(keys.toComputer))
        assertEquals("c3dfd83c1f2ed411b9d8afcf6a3fcdffbe1f62b2ca8adf39812312af4501621f", hex(keys.toPhone))
    }

    @Test
    fun `the keys of a handshake`() {
        val phone = KeyPair(all(31))
        val computerEphemeral = publicOf(41)
        val ee = phone.agree(computerEphemeral)
        val es = phone.agree(publicOf(5))
        val keys = linkKeys(ee, es, phone.public, computerEphemeral, "certificate".toByteArray())
        assertEquals("5ccf9b9b101bad52a7faab238e47d37cd0d02421972a96d59fbf2bb594ae5250", hex(keys.toComputer))
        assertEquals("0135913f04a171e31ac9fbdf9a9f79c187a30f0fc43df3c1ee2038d66b472208", hex(keys.toPhone))
    }

    @Test
    fun `sealed frames`() {
        val frames = listOf(
            "first" to "4f60e5931c068e0114dde867506c875b88324cd01b",
            "" to "4b67158f84f3f1d8b1d9be1b9c3246de",
            "{\"type\":\"send\",\"text\":\"سلام\"}" to
                "3a443d95edce6067e1c84b8bda67ca7941e73622db4fcbafadbca5e10d96c5991a3bab7ccf8e6e6a424dbc836f98f25e67",
        )
        val sealing = ChannelCipher(all(3))
        val opening = ChannelCipher(all(3))
        for ((plain, sealed) in frames) {
            assertEquals(sealed, hex(sealing.seal(plain.toByteArray())))
            assertEquals(plain, String(opening.open(unhex(sealed))))
        }
        refused("out of order") { ChannelCipher(all(3)).open(unhex(frames[1].second)) }
    }

    @Test
    fun `a changed frame does not open`() {
        val plain = all(9, 100)
        val sealed = ChannelCipher(all(3)).seal(plain)
        assertArrayEquals("the plain bytes are left as they were", all(9, 100), plain)
        assertArrayEquals(plain, ChannelCipher(all(3)).open(sealed))
        for (index in sealed.indices) refused("byte $index") { ChannelCipher(all(3)).open(sealed.changedAt(index)) }
        for (length in listOf(0, 15, 16, sealed.size - 1)) {
            refused("length $length") { ChannelCipher(all(3)).open(sealed.copyOf(length)) }
        }
    }

    @Test
    fun `a replayed, dropped or reordered frame does not open`() {
        val sealing = ChannelCipher(all(3))
        val sealed = List(3) { sealing.seal(byteArrayOf(it.toByte())) }
        for (order in listOf(listOf(0, 0), listOf(1), listOf(0, 2), listOf(0, 1, 0))) {
            val opening = ChannelCipher(all(3))
            order.dropLast(1).forEach { assertEquals(it.toByte(), opening.open(sealed[it]).single()) }
            refused("$order") { opening.open(sealed[order.last()]) }
        }
    }

    @Test
    fun `a piece of an attachment`() {
        assertArrayEquals(byteArrayOf(0, 0, 0, 0, 0, 0, 0, 1, 2, 0x52, 0x49, 0x46), pieceFrame(258, "RIF".toByteArray()))
    }

    private val signed = unhex(
        "0a6e0a10070707070707070707070707070707071210010101010101010101010101010101011a100a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a" +
            "2207557365722031302a2050a61409b1ddd0325e9b16b700e719e9772c07000b1bd7786e907c653d20495d3a0308d00f4206757365723130" +
            "12409708f9b8353d72fdeba4058855a9125c85907e4aa417b9326b2894cb5fcc513032c3178133438090361edf44123b66666ae6d1f8f1f8" +
            "cb6941605251d7cb1605",
    )

    @Test
    fun `the certificate of the desktop opens`() {
        val certificate = openCertificate(testServerKey, signed)
        assertEquals("User 10" to "user10", certificate.fullName to certificate.username)
        assertEquals(0L to 2000L, certificate.issuedAt to certificate.expiresAt)
        assertArrayEquals(publicOf(5), certificate.publicKey)
        // The computer of the tests signs the same one.
        assertArrayEquals(signed, signedCertificate(TestCertificate(fullName = "User 10")))
    }

    /** Made by the desktop (demo.rs of the crate `phone-protocol`). */
    @Test
    fun `the certificate of a computer in demo mode opens for the demo account only`() {
        val certificate = openCertificate(
            testServerKey,
            unhex(
                "0a282a200505050505050505050505050505050505050505050505050505050505050505420464656d6f" +
                    "124019fa512ce0a44c43793477b5d3b3057ff23143bfbdc610738f98b607fde1b34dcc4f989702706cacfeec61da53c6e0fad1ea20" +
                    "2e3b8817c2aa4908d9ed220603",
            ),
        )
        assertEquals(DEMO_USERNAME to true, certificate.username to certificate.isDemo)
        assertFalse(openCertificate(testServerKey, signed).isDemo)
        for (username in listOf("user10", "", "Demo", "demo2")) {
            refused(username) { openCertificate(testServerKey, signedCertificate(TestCertificate(demo = true, username = username))) }
        }
    }

    @Test
    fun `a certificate of another server, or changed, is refused`() {
        refused { openCertificate(signingPublicKey(9), signed) }
        refused { openCertificate(testServerKey, signedCertificate(TestCertificate(signer = 9))) }
        // Not even as the demo, which gets a password of its own.
        val demo = signedCertificate(TestCertificate(signer = 9, username = DEMO_USERNAME))
        refused("a forged demo") { openCertificate(testServerKey, demo) }
        // The server's real one does not open the one of these tests either.
        refused { openCertificate(serverKey(), signed) }
        for (index in 2 until signed.size) refused("byte $index") { openCertificate(testServerKey, signed.changedAt(index)) }
        for (length in signed.indices) refused("length $length") { openCertificate(testServerKey, signed.copyOf(length)) }
    }

    @Test
    fun `RFC 8032 signatures`() {
        for ((key, message, signature) in listOf(
            Triple(
                "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
                "",
                "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
            ),
            Triple(
                "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
                "af82",
                "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a",
            ),
        )) {
            assertTrue(verifySignature(unhex(key), unhex(message), unhex(signature)))
            assertFalse(verifySignature(unhex(key), unhex(message + "00"), unhex(signature)))
            assertFalse(verifySignature(unhex(key), unhex(message), unhex(signature).copyOfRange(1, 64)))
            assertFalse(verifySignature(unhex(key).copyOf(31), unhex(message), unhex(signature)))
        }
    }

    /** MC-5: the password goes only where the server signed exactly this account, and only before it expires. */
    @Test
    fun `the password goes only to the signed username`() {
        fun may(signed: String, typed: String, now: Long = 0) =
            PeerCertificate(ByteArray(32), username = signed, expiresAt = 2000).mayGetPasswordOf(typed, now)
        assertTrue(may("n.tavakoli", "n.tavakoli", 1999) && may("n.tavakoli", " N.Tavakoli ", 1999))
        assertFalse("expired", may("n.tavakoli", "n.tavakoli", 2000))
        for ((signed, typed) in listOf(
            "" to "",
            "" to " ",
            "n.tavakoli" to "",
            "n.tavakoli" to "n.tavakol",
            "n.tavakoli" to "n.tavakoli2",
            // A Cyrillic letter, and the Kelvin sign, which lowercases to an ASCII k.
            "n.tav\u0430koli" to "n.tavakoli",
            "n.tav\u0430koli" to "n.tav\u0430koli",
            "n.tavakoli" to "n.tava\u212aoli",
        )) assertFalse("$signed $typed", may(signed, typed))
    }

    @Test
    fun `strict json`() {
        assertJson(
            Json("a" to listOf(1, -2.5, true, null, "سلام\n\"\\\u0001"), "b" to Json()),
            Json.parse(" {\"a\": [1, -2.5, true, null, \"\\u0633لام\\n\\\"\\\\\\u0001\"], \"b\": {}} ".toByteArray()),
        )
        val text = Json("a" to "x\"\\\n\u0001😀", "b" to listOf(1, null))
        assertJson(text, Json.parse(text.encode()))
        for (bad in listOf(
            "", "[1]", "1", "null", "{", "{}}", "{\"a\"}", "{\"a\":}", "{\"a\":1,}", "{a:1}", "{\"a\":01}", "{\"a\":+1}", "{\"a\":1.}",
            "{\"a\":nul}", "{\"a\":\"\n\"}", "{\"a\":\"\\x\"}", "{\"a\":\"\\u12\"}", "{\"a\":\"", "{\"a\":[1 2]}", "{\"a\":99999999999999999999}",
            "{\"a\":" + "[".repeat(100_000),
        )) refused(bad.take(30)) { Json.parse(bad.toByteArray()) }
        refused("no UTF-8") { Json.parse("{\"a\":\"".toByteArray() + 0xff.toByte() + "\"}".toByteArray()) }
    }
}
