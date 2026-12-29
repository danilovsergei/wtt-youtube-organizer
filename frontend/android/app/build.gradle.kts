plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.flutter_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        buildConfig = true
    }

    defaultConfig {
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        val targetPlatform = project.findProperty("target-platform") as? String
        if (!targetPlatform.isNullOrBlank()) {
            val mappedAbis = targetPlatform
                .split(",")
                .mapNotNull {
                    when (it.trim()) {
                        "android-arm64" -> "arm64-v8a"
                        "android-arm" -> "armeabi-v7a"
                        "android-x64" -> "x86_64"
                        else -> null
                    }
                }
            if (mappedAbis.isNotEmpty()) {
                ndk {
                    abiFilters.clear()
                    abiFilters.addAll(mappedAbis)
                }
            }
        }
    }

    flavorDimensions += "distribution"
    productFlavors {
        create("play") {
            dimension = "distribution"
            applicationId = "io.github.danilovsergei.wtt"
            manifestPlaceholders["appName"] = "TT Match Organizer"
            buildConfigField("boolean", "ALLOW_SIDELOAD", "false")
        }
        create("github") {
            dimension = "distribution"
            applicationId = "io.github.danilovsergei.wtt.github"
            manifestPlaceholders["appName"] = "TT Organizer Hosted"
            buildConfigField("boolean", "ALLOW_SIDELOAD", "true")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

androidComponents {
    onVariants(selector().withFlavor("distribution" to "play")) { variant ->
        variant.packaging.jniLibs.excludes.addAll(
            listOf(
                "**/libmpv.so",
                "**/libav*.so",
                "**/libsw*.so",
                "**/libmediakitandroidhelper.so",
                "**/libplayer.so",
                "**/libc++_shared.so",
            )
        )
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
    implementation("androidx.core:core-ktx:1.13.1")
}
