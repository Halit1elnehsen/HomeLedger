plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Firebase remains optional for local builds. CI supplies the ignored config file.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

val signingPath = System.getenv("SOFTHOME_KEYSTORE_PATH")
val signingStorePassword = System.getenv("SOFTHOME_KEYSTORE_PASSWORD")
val signingAlias = System.getenv("SOFTHOME_KEY_ALIAS")
val signingKeyPassword = System.getenv("SOFTHOME_KEY_PASSWORD")
val hasReleaseSigning = listOf(signingPath, signingStorePassword, signingAlias, signingKeyPassword)
    .all { !it.isNullOrBlank() }
val isReleaseTask = gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) }
if (isReleaseTask && !hasReleaseSigning) {
    throw GradleException("Release signing is required. Set the four SOFTHOME signing variables; see docs/android-release.md.")
}

android {
    namespace = "com.softhome.app"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.softhome.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(signingPath!!)
                storePassword = signingStorePassword
                keyAlias = signingAlias
                keyPassword = signingKeyPassword
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = false
            signingConfig = if (hasReleaseSigning) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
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
