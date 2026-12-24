plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

import java.util.Properties

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}
val releaseStoreFile = keystoreProperties.getProperty("storeFile")
val releaseSigningConfigured = !releaseStoreFile.isNullOrBlank() &&
    !keystoreProperties.getProperty("keyAlias").isNullOrBlank() &&
    !keystoreProperties.getProperty("keyPassword").isNullOrBlank() &&
    !keystoreProperties.getProperty("storePassword").isNullOrBlank()

val releaseTaskRequested = gradle.startParameter.taskNames.any {
    it.contains("release", ignoreCase = true)
}

if (releaseTaskRequested && !releaseSigningConfigured) {
    throw GradleException(
        "Production release requires android/key.properties and a non-debug keystore."
    )
}

if (releaseSigningConfigured && !rootProject.file(releaseStoreFile!!).exists()) {
    throw GradleException("Configured Android release keystore does not exist: $releaseStoreFile")
}

android {
    namespace = "com.muthbat.muthbat"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.muthbat.muthbat"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appLabel"] = "مُثبَت"
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
            storePassword = keystoreProperties.getProperty("storePassword")
            storeFile = releaseStoreFile?.let { rootProject.file(it) }
        }
    }

    buildTypes {
        debug {
            if (providers.gradleProperty("authOperationalTest").orNull == "true") {
                applicationIdSuffix = ".auth_operational_test"
                // Tell the side-by-side test copy apart on the launcher.
                manifestPlaceholders["appLabel"] = "مُثبَت تجريبي"
            }
        }
        release {
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    // Package only the processors asked for with -Ptarget-platform. The Flutter
    // plugin adds all three to every build type, which defaultConfig cannot
    // narrow, so a one-processor APK kept plugin libraries for the others.
    val requestedAbis = providers.gradleProperty("target-platform").orNull
        .orEmpty().split(",").mapNotNull {
            when (it.trim()) {
                "android-arm64" -> "arm64-v8a"
                "android-arm" -> "armeabi-v7a"
                "android-x64" -> "x86_64"
                else -> null
            }
        }
    val splitPerAbi = providers.gradleProperty("split-per-abi").orNull == "true"
    if (!splitPerAbi && requestedAbis.isNotEmpty()) {
        buildTypes.configureEach {
            ndk {
                abiFilters.clear()
                abiFilters.addAll(requestedAbis)
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
