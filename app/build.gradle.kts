import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
}

/** The file [name] in the project's folder; empty when it is not there. */
fun properties(name: String) = Properties().apply {
    val file = rootProject.file(name)
    if (file.exists()) file.inputStream().use(::load)
}

/** Settings of this computer's builds: `-P<name>=...`, or a line in local.properties. */
val local = properties("local.properties")
fun setting(name: String) = (providers.gradleProperty(name).orNull ?: local.getProperty(name)).orEmpty().trim()

/** The development server's public key, as in the desktop's auth.rs: for a server on the local network only (SEC-060). */
val developmentKey = "Uiy7cmF7oPw2nz1EKN5Hyk1lKZyxniSRF6UBkGiOuAA="

/** The key of the trial that is over (SEC-024): no build takes it. */
val trialKey = "N72j5NFNAyeScUyDkL51DSRPP6zCgK9LWuTGfTUR74U="

/** Signs for the invented computers of the desktop's phone_test_host: for a debug build with a typed address only. */
val testHostKey = "GX9rI+FshTLGq8g4+s1ep4m+DHaykgM0A5v6iz02jWE="

/** Where the app asks for its new versions: https, or the plain address of a server on the local network. Empty: nowhere. */
val serverUrl = setting("serverUrl").trimEnd('/')

/** The server's public key, which signs for the clinic's computers. */
val serverKey = setting("serverKey").ifEmpty { developmentKey }

/** The folder of the signing key. It is outside of Git, and nothing of it is printed. */
val signingFolder = providers.environmentVariable("DENTAL_SIGNING_KEY_DIR").map(::File)
    .getOrElse(rootProject.file(".local/signing-key"))
val signingKey = Properties().apply {
    val description = signingFolder.resolve("key.properties")
    if (description.exists()) description.inputStream().use(::load)
}

/**
 * Every release gets a version of its own: version.properties names the last one, and is written when a new one is built. A phone
 * takes a higher number only. `-PappVersion=1.1.0`: this one in place of the next.
 */
val lastVersion = properties("version.properties")
val appVersion = setting("appVersion").ifEmpty {
    lastVersion.getProperty("name").split('.').map(String::toInt).let { (major, minor, patch) -> "$major.$minor.${patch + 1}" }
}
val appCode = lastVersion.getProperty("code").toInt() + 1

/** The question of dental-server/internal/releases/phone.go. Android refuses the file of a build with another id. */
val updateAddress = if (serverUrl.isEmpty()) "" else "$serverUrl/updates/phone/android/$appVersion"

android {
    namespace = "ir.dental.mobile"
    compileSdk = 37

    defaultConfig {
        applicationId = "ir.dental.mobile"
        minSdk = 26
        // From 37 on, Android hides the clinic's computers until the user allows "nearby devices" (ACCESS_LOCAL_NETWORK), and
        // the app has no screen for that yet.
        targetSdk = 36
        versionCode = appCode
        versionName = appVersion
        buildConfigField("String", "SERVER_KEY", "\"$serverKey\"")
        buildConfigField("String", "UPDATE_ADDRESS", "\"$updateAddress\"")
        // Plain http only when the server has nothing better. The computers are not reached over http at all.
        manifestPlaceholders["cleartext"] = serverUrl.startsWith("http://").toString()
    }

    signingConfigs {
        create("release") {
            if (!signingKey.isEmpty) {
                storeFile = signingFolder.resolve(signingKey.getProperty("storeFile"))
                storePassword = signingKey.getProperty("storePassword")
                keyAlias = signingKey.getProperty("keyAlias")
                keyPassword = signingKey.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        debug {
            // Beside the real app, which it can never update.
            applicationIdSuffix = ".debug"
            // `-PtypedAddress=10.0.2.2:47616`: an emulator gets no presence records.
            val typed = providers.gradleProperty("typedAddress").getOrElse("")
            buildConfigField("String", "TYPED_ADDRESS", "\"$typed\"")
            // The address of the test host, whose computers no other build believes.
            if (typed.isNotEmpty()) buildConfigField("String", "SERVER_KEY", "\"$testHostKey\"")
        }
        release {
            isMinifyEnabled = true
            vcsInfo.include = false
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            buildConfigField("String", "TYPED_ADDRESS", "\"\"")
            // The id of the app that is on the phones: with another one, no build would update it.
            applicationIdSuffix = ".personal"
            signingConfig = signingConfigs.getByName("release")
        }
    }

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // The rest of this block keeps the APK small.
    androidResources {
        localeFilters += "fa"
    }

    dependenciesInfo {
        includeInApk = false // only Google Play reads it, from the bundle
        includeInBundle = false
    }

    packaging {
        resources.excludes += setOf("kotlin/**", "META-INF/**", "DebugProbesKt.bin", "**/*.proto", "**/*.properties")
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
        unitTests.all {
            it.maxParallelForks = 4
            // The tests against the desktop run only beside its test host (README.md), so that is part of their result.
            it.inputs.property("testHost", System.getenv("DENTAL_PHONE_TEST_CONTROL").orEmpty())
        }
    }
}

/** No release that is unsigned, or that would trust the wrong server. */
fun checkBefore(variant: String, problem: () -> String?) = tasks.matching { it.name == "pre${variant}Build" }.configureEach {
    // Read now: a task must not reach back into this file.
    val found = problem()
    doFirst { found?.let { throw GradleException(it) } }
}

checkBefore("Release") {
    val (last, next) = listOf(lastVersion.getProperty("name"), appVersion).map { name ->
        Regex("(\\d{1,4})\\.(\\d{1,4})\\.(\\d{1,4})").matchEntire(name)?.destructured?.toList()?.fold(0L) { all, part -> all * 10_000 + part.toLong() }
    }
    val length = runCatching { Base64.getDecoder().decode(serverKey).size }.getOrNull()
    when {
        signingKey.isEmpty -> "No key.properties in the folder of the signing key: $signingFolder"
        last == null || next == null || next <= last -> "The version $appVersion must be three numbers, higher than those in version.properties"
        length != 32 -> "serverKey must be the server's 32-byte public key in base64"
        serverKey == testHostKey -> "The key of the test host is for the emulator only"
        serverKey == trialKey -> "The trial server's key is for no release"
        serverUrl.startsWith("https://") && serverKey == developmentKey ->
            "With a server on the internet, serverKey must be its public key: the development key is for the local network only"
        serverUrl.isNotEmpty() && !Regex("https://.+|http://(localhost|\\d+(\\.\\d+){3})(:\\d+)?").matches(serverUrl) ->
            "serverUrl must be https://<the server>, or http://<an IP address>:8080 on the local network"
        else -> null
    }
}

// The APK also goes to <project root>/build, where it is easy to find; only now is its version used up.
val saveRelease = tasks.register<Copy>("saveRelease") {
    dependsOn("assembleRelease")
    from(layout.buildDirectory.dir("outputs/apk/release")) { include("*.apk") }
    into(rootProject.layout.projectDirectory.dir("build"))
    val name = "dental-android-$appVersion.apk"
    rename { name }
    val file = rootProject.file("version.properties")
    val content = "# The last version that was built (app/build.gradle.kts). Commit it with the build.\nname=$appVersion\ncode=$appCode\n"
    val hasServer = serverUrl.isNotEmpty()
    doLast {
        file.writeText(content)
        logger.lifecycle("Built build/$name")
        if (!hasServer) logger.warn("No serverUrl in local.properties: this app does not look for new versions of itself")
    }
}
tasks.matching { it.name == "assembleRelease" }.configureEach { finalizedBy(saveRelease) }

dependencies {
    // X25519, Ed25519 and XChaCha20-Poly1305: Android has them only since version 13, and not all of them.
    implementation("com.google.crypto.tink:tink-android:1.24.0") { isTransitive = false }
    // Reads QR codes.
    implementation("com.google.zxing:core:3.6.0")

    testImplementation("junit:junit:4.13.2")
}
