// The public half of the server's signing key, fixed when the app is built (MC-7). app/build.gradle.kts chooses and checks it.
package ir.dental.mobile.link

import ir.dental.mobile.BuildConfig
import java.util.Base64

/**
 * Signs what a computer in demo mode says of itself, and is public on purpose: it proves nothing but "this is a demo"
 * (demo.rs of the desktop's crate `phone-protocol`). It opens certificates of [DEMO_USERNAME] only.
 */
private const val DEMO = "EDDlSehzhQ7zpPyRctBlZaOGSKTW/tUQ4s2ztsQW36g="
const val DEMO_USERNAME = "demo"

/** The only password a computer in demo mode is sent. */
const val DEMO_PASSWORD = "demo"

fun demoKey(): ByteArray = Base64.getDecoder().decode(DEMO)

fun serverKey(): ByteArray = Base64.getDecoder().decode(BuildConfig.SERVER_KEY).also { check(it.size == KEY_LENGTH) }
