import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Builds without the camera packages, made by tool/test_build: "debug", or "trial" for the one phone of the trial. Null: the app.
val testBuild = providers.gradleProperty("testBuild").orNull

// The trial server's public key goes into the trial build and into no other.
val trialServerKey = providers.environmentVariable("DENTAL_TRIAL_PUBLIC_KEY").orNull.orEmpty()
if (testBuild == "trial") {
    val keyLength = runCatching { Base64.getDecoder().decode(trialServerKey).size }.getOrNull()
    check(keyLength == 32) { "DENTAL_TRIAL_PUBLIC_KEY must be the trial server's 32-byte public key in base64" }
    val defines =
        providers.gradleProperty("dart-defines").orNull.orEmpty().split(",").map { String(Base64.getDecoder().decode(it)) }
    check(defines.containsAll(listOf("TEST_BUILD=true", "BRIDGE=real"))) { "The trial build has its bar and the real client" }
} else {
    check(trialServerKey.isEmpty()) { "DENTAL_TRIAL_PUBLIC_KEY is for the trial build only" }
}

android {
    namespace = "ir.dental.mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "ir.dental.mobile"
        minSdk = 26
        // Not Flutter's default: from 37 on, Android hides the clinic's computers until the user allows "nearby devices"
        // (ACCESS_LOCAL_NETWORK), and the app has no screen for that yet.
        targetSdk = 36
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Their own name and id, so they stand beside the real app and can never update it.
    if (testBuild == "debug") {
        defaultConfig.applicationIdSuffix = ".test"
        sourceSets.getByName("debug").manifest.srcFile("src/testBuild/AndroidManifest.xml")
    }
    if (testBuild == "trial") {
        defaultConfig.applicationIdSuffix = ".trial"
        sourceSets.getByName("release").manifest.srcFile("src/testBuild/AndroidManifest.xml")
        buildTypes.getByName("release").signingConfig =
            signingConfigs.create("trial") {
                val folder = file(providers.environmentVariable("DENTAL_TRIAL_KEY_DIR").get())
                val key = Properties().apply { folder.resolve("key.properties").inputStream().use { load(it) } }
                storeFile = folder.resolve(key.getProperty("storeFile"))
                storePassword = key.getProperty("storePassword")
                keyAlias = key.getProperty("keyAlias")
                keyPassword = key.getProperty("storePassword")
            }
        buildTypes.getByName("release").isMinifyEnabled = false
        buildTypes.getByName("release").isShrinkResources = false
    }

    // No signing config for release: without the real key (key.properties, later) a release APK stays unsigned and
    // cannot be installed. It must never fall back to the debug key.
}

if (testBuild != null) {
    androidComponents.beforeVariants { it.enable = it.buildType == if (testBuild == "trial") "release" else "debug" }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
