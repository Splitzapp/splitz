import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: android/key.properties (never committed) names storeFile,
// storePassword, keyAlias and keyPassword. Without it a release build stops;
// it is never signed with the debug key.
val releaseKeys = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

// SPLITZ_NETWORK as lib/src/build_network.dart reads it: `test` makes the
// testnet build, which installs beside the mainnet app under its own id and
// name; unset or `main` is the ordinary one.
val splitzNetwork = providers.gradleProperty("dart-defines").orNull.orEmpty()
    .split(",").filter { it.isNotBlank() }
    .map { String(Base64.getDecoder().decode(it.trim()), Charsets.UTF_8) }
    .lastOrNull { it.startsWith("SPLITZ_NETWORK=") }
    ?.substringAfter("=").orEmpty()
require(splitzNetwork in listOf("", "main", "test")) {
    "SPLITZ_NETWORK must be main or test."
}
val testnetBuild = splitzNetwork == "test"

// Flutter lets an APK hold every ABI, and dependencies bring libraries for all
// of them. Android installs an APK on any ABI it has a library for, so the
// ABIs this build has no Flutter engine for, or tool/native.sh built no
// library for, are left out.
val flutterAbis = mapOf(
    "android-arm" to "armeabi-v7a",
    "android-arm64" to "arm64-v8a",
    "android-x64" to "x86_64",
)
val builtAbis = providers.gradleProperty("target-platform").orNull
    ?.split(",")?.mapNotNull { flutterAbis[it.trim()] }.orEmpty()
    .filter { file("src/main/jniLibs/$it/libsplitz_native.so").exists() }

android {
    namespace = "app.splitz.splitz_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId =
            if (testnetBuild) "app.splitz.splitz_app.testnet" else "app.splitz.splitz_app"
        manifestPlaceholders["appLabel"] = if (testnetBuild) "Splitz Testnet" else "Splitz"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    packaging {
        jniLibs {
            if (builtAbis.isNotEmpty()) {
                excludes += (flutterAbis.values - builtAbis.toSet()).map { "lib/$it/**" }
            }
        }
    }

    signingConfigs {
        if (!releaseKeys.isEmpty) {
            create("release") {
                storeFile = file(releaseKeys.getProperty("storeFile"))
                storePassword = releaseKeys.getProperty("storePassword")
                keyAlias = releaseKeys.getProperty("keyAlias")
                keyPassword = releaseKeys.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
        }
    }
}

flutter {
    source = "../.."
}

gradle.taskGraph.whenReady {
    val release = allTasks.any { it.project == project && it.name.contains("Release") }
    if (release && android.signingConfigs.findByName("release") == null) {
        throw GradleException(
            "A release build needs android/key.properties naming its keystore " +
                "(storeFile, storePassword, keyAlias, keyPassword); it is not " +
                "signed with the debug key."
        )
    }
}
