plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val testBuild = providers.gradleProperty("testBuild").orNull == "true"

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
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // The test build (tool/test_build): its own name and id, so it stands beside the real app, and debug only.
    if (testBuild) {
        defaultConfig.applicationIdSuffix = ".test"
        sourceSets.getByName("debug").manifest.srcFile("src/testBuild/AndroidManifest.xml")
    }

    // No signing config for release: without the real key (key.properties, later) a release APK stays unsigned and
    // cannot be installed. It must never fall back to the debug key.
}

if (testBuild) {
    androidComponents.beforeVariants { it.enable = it.buildType == "debug" }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
