import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
}

/** The development server's public key, as in the desktop's auth.rs: for the debug and the personal build only (SEC-060). */
val developmentKey = "Uiy7cmF7oPw2nz1EKN5Hyk1lKZyxniSRF6UBkGiOuAA="

/** The key of the trial that is over (SEC-024): no build takes it. */
val trialKey = "N72j5NFNAyeScUyDkL51DSRPP6zCgK9LWuTGfTUR74U="

/** Signs for the invented computers of the desktop's phone_test_host: for a debug build with a typed address only. */
val testHostKey = "GX9rI+FshTLGq8g4+s1ep4m+DHaykgM0A5v6iz02jWE="

/** `-PserverKey=<base64>`: the real server's public key, for a release build, which stays unsigned here. */
val releaseKey = providers.gradleProperty("serverKey").orNull

/** The folder of the personal build's signing key. It is outside of Git, and nothing of it is printed. */
val signingFolder = providers.environmentVariable("DENTAL_PERSONAL_KEY_DIR").map(::File)
    .getOrElse(rootProject.file(".local/signing-key"))
val signingKey = Properties().apply {
    val description = signingFolder.resolve("key.properties")
    if (description.exists()) description.inputStream().use(::load)
}

android {
    namespace = "ir.dental.mobile"
    compileSdk = 37

    defaultConfig {
        applicationId = "ir.dental.mobile"
        minSdk = 26
        // From 37 on, Android hides the clinic's computers until the user allows "nearby devices" (ACCESS_LOCAL_NETWORK), and
        // the app has no screen for that yet.
        targetSdk = 36
        versionCode = 2
        versionName = "1.0.0"
        buildConfigField("String", "SERVER_KEY", "\"$developmentKey\"")
    }

    signingConfigs {
        create("personal") {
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
            buildConfigField("String", "SERVER_KEY", "\"${releaseKey.orEmpty()}\"")
            buildConfigField("String", "TYPED_ADDRESS", "\"\"")
            // No signing: it must never fall back to another key.
        }
        // The client's own signed app for his local server. Never published.
        create("personal") {
            initWith(getByName("release"))
            applicationIdSuffix = ".personal"
            versionNameSuffix = "-personal"
            buildConfigField("String", "SERVER_KEY", "\"$developmentKey\"")
            signingConfig = signingConfigs.getByName("personal")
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

/** No release that trusts the development server, and no unsigned personal app. */
fun checkBefore(variant: String, problem: () -> String?) = tasks.matching { it.name == "pre${variant}Build" }.configureEach {
    // Read now: a task must not reach back into this file.
    val found = problem()
    doFirst { found?.let { throw GradleException(it) } }
}

checkBefore("Release") {
    val length = runCatching { Base64.getDecoder().decode(releaseKey.orEmpty()).size }.getOrNull()
    when {
        length != 32 -> "A release needs -PserverKey=<the server's 32-byte public key in base64>"
        releaseKey == developmentKey -> "The development key is for the personal build only"
        releaseKey == testHostKey -> "The key of the test host is for the emulator only"
        releaseKey == trialKey -> "The trial server's key is for no release"
        else -> null
    }
}
checkBefore("Personal") {
    if (signingKey.isEmpty) "No key.properties in the folder of the signing key: $signingFolder" else null
}

// The personal APK also goes to <project root>/build, where it is easy to find.
val copyPersonal = tasks.register<Copy>("copyPersonal") {
    from(layout.buildDirectory.dir("outputs/apk/personal")) { include("*.apk") }
    into(rootProject.layout.projectDirectory.dir("build"))
    rename { "dental-android-personal.apk" }
}
tasks.matching { it.name == "assemblePersonal" }.configureEach { finalizedBy(copyPersonal) }

dependencies {
    // X25519, Ed25519 and XChaCha20-Poly1305: Android has them only since version 13, and not all of them.
    implementation("com.google.crypto.tink:tink-android:1.24.0") { isTransitive = false }
    // Reads QR codes.
    implementation("com.google.zxing:core:3.6.0")

    testImplementation("junit:junit:4.13.2")
}
