plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseStore = providers.environmentVariable("MCLUB_ANDROID_KEYSTORE")
val releaseStorePassword = providers.environmentVariable("MCLUB_ANDROID_KEYSTORE_PASSWORD")
val releaseAlias = providers.environmentVariable("MCLUB_ANDROID_KEY_ALIAS")
val releaseKeyPassword = providers.environmentVariable("MCLUB_ANDROID_KEY_PASSWORD")
val releaseSigning = listOf(releaseStore, releaseStorePassword, releaseAlias, releaseKeyPassword)
require(releaseSigning.none { it.isPresent } || releaseSigning.all { it.isPresent }) {
    "Configure all four MCLUB_ANDROID signing variables."
}

val sellerBuild = providers.environmentVariable("MCLUB_SELLER_BUILD").orNull == "1"

android {
    namespace = "kz.milanium.m_club"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = if (sellerBuild) "kz.milanium.m_club.partner" else "kz.milanium.m_club"
        manifestPlaceholders["mclubAdMobAppId"] = providers.environmentVariable("MCLUB_ADMOB_ANDROID_APP_ID")
            .orElse("ca-app-pub-3940256099942544~3347511713").get()
        manifestPlaceholders["clubAppLabel"] = if (sellerBuild) "Privora Партнёр" else "M Club"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    if (releaseSigning.all { it.isPresent }) {
        signingConfigs.create("release") {
            storeFile = file(releaseStore.get())
            storePassword = releaseStorePassword.get()
            keyAlias = releaseAlias.get()
            keyPassword = releaseKeyPassword.get()
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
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

dependencies {
    implementation("com.google.android.play:integrity:1.5.0")
}
