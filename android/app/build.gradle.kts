import com.android.build.api.artifact.SingleArtifact
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Builds without the camera packages, made by tool/test_build: "debug", or "trial" for the one phone of the trial. Null: the app.
val testBuild = providers.gradleProperty("testBuild").orNull

/** The `--dart-define`s: they choose the server key, and lib/bridge/link/server_key.dart does not compile with a wrong choice. */
val defines: Map<String, String> =
    providers.gradleProperty("dart-defines").orNull.orEmpty().split(",").filter { it.isNotEmpty() }
        .map { String(Base64.getDecoder().decode(it)) }.associate { it.substringBefore("=") to it.substringAfter("=", "") }

// The trial server's public key goes into the trial build and into no other.
if (testBuild == "trial") {
    val keyLength = runCatching { Base64.getDecoder().decode(defines["DENTAL_TRIAL_PUBLIC_KEY"].orEmpty()).size }.getOrNull()
    check(keyLength == 32) { "DENTAL_TRIAL_PUBLIC_KEY must be the trial server's 32-byte public key in base64" }
    check(listOf("TEST_BUILD", "TRIAL_BUILD").all { defines[it] == "true" } && defines["BRIDGE"] == "real") {
        "The trial build has its bar and the real client"
    }
} else {
    check("DENTAL_TRIAL_PUBLIC_KEY" !in defines && "TRIAL_BUILD" !in defines) { "The trial server's key is for the trial build only" }
}

// The client's own signed build for his local server (SEC-060), made by tool/build_personal.dart. Never published.
val personalBuild = providers.gradleProperty("personalBuild").isPresent
if (personalBuild) {
    check(testBuild == null) { "personalBuild and testBuild are different builds" }
    check(defines["PERSONAL_BUILD"] == "true" && defines["BRIDGE"] == "real") { "The personal build has the real client and its key" }
    check("TEST_BUILD" !in defines) { "The personal build is no test build" }
} else {
    check("PERSONAL_BUILD" !in defines) { "PERSONAL_BUILD is for tool/build_personal.dart only" }
}

android {
    namespace = "ir.dental.mobile"
    // Not Flutter's default: permission_handler needs 37. It changes nothing on the phone; targetSdk below does.
    compileSdk = 37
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

    if (personalBuild) {
        defaultConfig.applicationIdSuffix = ".personal"
        defaultConfig.versionNameSuffix = "-personal"
        buildTypes.getByName("release").signingConfig =
            signingConfigs.create("personal") {
                val folder = file(providers.environmentVariable("DENTAL_PERSONAL_KEY_DIR").get())
                val key = Properties().apply { folder.resolve("key.properties").inputStream().use { load(it) } }
                storeFile = folder.resolve(key.getProperty("storeFile"))
                storePassword = key.getProperty("storePassword")
                keyAlias = key.getProperty("keyAlias")
                keyPassword = key.getProperty("storePassword")
            }
        // As in the trial: nothing is left out that only a run on a phone would miss.
        buildTypes.getByName("release").isMinifyEnabled = false
        buildTypes.getByName("release").isShrinkResources = false
    }

    // No signing config for release: without the real key (key.properties, later) a release APK stays unsigned and
    // cannot be installed. It must never fall back to the debug key.
}

if (testBuild != null || personalBuild) {
    androidComponents.beforeVariants { it.enable = it.buildType == if (testBuild == "debug") "debug" else "release" }
}

/** Which server key the packed app trusts: the development key in the personal build, and in no other release (SEC-060). */
abstract class CheckServerKey : DefaultTask() {
    @get:InputFiles
    abstract val libraries: DirectoryProperty

    @get:InputFile
    abstract val keys: RegularFileProperty

    @get:Input
    abstract val personal: Property<Boolean>

    @TaskAction
    fun check() {
        val development = Regex("const _development = '([^']{44})';").find(keys.get().asFile.readText())!!.groupValues[1]
        // The app's compiled Dart code.
        val apps = libraries.get().asFile.walk().filter { it.name == "libapp.so" }.toList()
        check(apps.isNotEmpty()) { "No compiled Dart code to check" }
        val trusting = apps.filter { development in it.readText(Charsets.ISO_8859_1) }
        if (personal.get()) {
            check(apps.map { it.parentFile.name } == listOf("arm64-v8a")) { "The personal build is for arm64 only" }
            check(trusting == apps) { "The packed app is not the personal build's" }
        } else {
            check(trusting.isEmpty()) { "The packed app trusts the development server" }
        }
    }
}

androidComponents.onVariants(androidComponents.selector().withBuildType("release")) { variant ->
    val checkServerKey =
        tasks.register<CheckServerKey>("checkServerKey") {
            libraries = variant.artifacts.get(SingleArtifact.MERGED_NATIVE_LIBS)
            keys = rootProject.layout.projectDirectory.file("../lib/bridge/link/server_key.dart")
            personal = personalBuild
        }
    // Before there is a file.
    tasks.configureEach { if (name == "packageRelease" || name == "packageReleaseBundle") dependsOn(checkServerKey) }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

// The media parts that run without a phone: `gradle :app:checkMedia`. Plain checks in a main(), so no test library is needed.
tasks.register<JavaExec>("checkMedia") {
    mainClass = "ir.dental.mobile.media.MediaTestKt"
    val compiled = tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().matching { it.name in listOf("compileDebugKotlin", "compileDebugUnitTestKotlin") }
    classpath(compiled, provider { compiled.map { it.libraries.filter { jar -> "kotlin-stdlib" in jar.name } } })
}

flutter {
    source = "../.."
}
