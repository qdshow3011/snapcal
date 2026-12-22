import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing, in priority order:
//   1. Environment variables ANDROID_KEYSTORE_PATH /
//      ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS /
//      ANDROID_KEY_PASSWORD (CI may inject these directly).
//   2. android/key.properties (CI writes it from the GitHub secrets
//      ANDROID_KEYSTORE_BASE64 / ANDROID_KEYSTORE_PASSWORD /
//      ANDROID_KEY_ALIAS / ANDROID_KEY_PASSWORD).
// Never commit the keystore, key.properties, or any password.
// Without either, release builds fall back to debug signing so local
// `flutter run --release` works; those builds are NOT distributable
// (cannot go to Play, cannot upgrade a release-signed install) and
// the build prints a loud warning below.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}
val envStoreFile = System.getenv("ANDROID_KEYSTORE_PATH")?.takeIf { it.isNotBlank() }
val hasReleaseSigning = envStoreFile != null || keystorePropertiesFile.exists()
if (!hasReleaseSigning) {
    println(
        "WARNING: no release signing configured (no ANDROID_KEYSTORE_PATH " +
            "env, no android/key.properties) - release build will be " +
            "DEBUG-signed and must not be distributed."
    )
}

android {
    namespace = "net.workbao.snapcal"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "net.workbao.snapcal"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = System.getenv("ANDROID_KEY_ALIAS")?.takeIf { it.isNotBlank() }
                    ?: keystoreProperties["keyAlias"] as String
                keyPassword = System.getenv("ANDROID_KEY_PASSWORD")?.takeIf { it.isNotBlank() }
                    ?: keystoreProperties["keyPassword"] as String
                storeFile = file(envStoreFile ?: keystoreProperties["storeFile"] as String)
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")?.takeIf { it.isNotBlank() }
                    ?: keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
