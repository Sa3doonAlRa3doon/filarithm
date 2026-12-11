import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use(keystoreProperties::load)
}

android {
    namespace = "ae.aveonex.filarithm"
    flavorDimensions += "edition"
    productFlavors {
        create("owner") {
            dimension = "edition"
            manifestPlaceholders["appLabel"] = "Filarithm Owner"
        }
        create("community") {
            dimension = "edition"
            applicationIdSuffix = ".community"
            manifestPlaceholders["appLabel"] = "Filarithm"
        }
    }
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    packaging {
        jniLibs {
            // Some AR dependencies publish every desktop/emulator ABI. Keep
            // sideloadable APKs mobile-only while leaving the Play AAB free to
            // include x86_64 when this environment flag is absent.
            if (System.getenv("FILARITHM_ARM_ONLY").equals("true", ignoreCase = true)) {
                excludes += setOf("**/x86/**", "**/x86_64/**")
            } else if (System.getenv("FILARITHM_X64_ONLY").equals("true", ignoreCase = true)) {
                // Device integration tests do not need the mobile release ABIs.
                // Keeping only the emulator ABI avoids slow streamed installs
                // of the large AR/ML native dependency set.
                excludes += setOf("**/armeabi-v7a/**", "**/arm64-v8a/**", "**/x86/**")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "ae.aveonex.filarithm"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = rootProject.file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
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
