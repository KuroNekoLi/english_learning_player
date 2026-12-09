import com.google.gms.googleservices.GoogleServicesPlugin.MissingGoogleServicesStrategy

plugins {
    id("com.android.application")
    id("com.google.gms.google-services")
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

// Debug/profile deliberately have no Firebase configuration.
googleServices {
    missingGoogleServicesStrategy = MissingGoogleServicesStrategy.WARN
}

val appleAuthEnabled = providers.gradleProperty("elpAppleAuth").orNull == "true"

android {
    sourceSets.getByName("main").java.srcDir(
        if (appleAuthEnabled) "src/appleAuth/kotlin" else "src/noAppleAuth/kotlin"
    )
    namespace = "com.linli.englishlearningplayer"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.linli.englishlearningplayer"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = if (appleAuthEnabled) maxOf(23, flutter.minSdkVersion) else flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        configureEach {
            if (name == "profile") manifestPlaceholders["appLabel"] = "ELP Debug"
        }
        debug {
            applicationIdSuffix = ".debug"
            manifestPlaceholders["appLabel"] = "ELP Debug"
        }
        release {
            manifestPlaceholders["appLabel"] = "ELP"
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    if (appleAuthEnabled) implementation("com.google.firebase:firebase-auth:24.0.1")
}

flutter {
    source = "../.."
}
