plugins {
    id("com.android.application") version "9.3.1" apply false
    // AGP compiles Kotlin itself; this pins the version it uses.
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}
