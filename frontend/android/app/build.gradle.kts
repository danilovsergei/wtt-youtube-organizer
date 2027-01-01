import java.io.File
import java.io.FileInputStream
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

fun signingValue(envKey: String, propKey: String): String? {
    val envVal = System.getenv(envKey)?.trim()
    if (!envVal.isNullOrEmpty()) return envVal
    val propVal = keystoreProperties.getProperty(propKey)?.trim()
    return if (!propVal.isNullOrEmpty()) propVal else null
}

val releaseStoreFile = signingValue("ANDROID_KEYSTORE_PATH", "storeFile")
val releaseStorePassword = signingValue("ANDROID_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = signingValue("ANDROID_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = signingValue("ANDROID_KEY_PASSWORD", "keyPassword")

val releaseSigningValues = listOf(
    releaseStoreFile,
    releaseStorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
)
val hasAnyReleaseSigning = releaseSigningValues.any { it != null }
val hasAllReleaseSigning = releaseSigningValues.all { it != null }

if (hasAnyReleaseSigning && !hasAllReleaseSigning) {
    throw GradleException(
        "Incomplete release signing configuration. Provide all four values " +
            "(ANDROID_KEYSTORE_PATH/storeFile, ANDROID_KEYSTORE_PASSWORD/storePassword, " +
            "ANDROID_KEY_ALIAS/keyAlias, ANDROID_KEY_PASSWORD/keyPassword)."
    )
}

val resolvedReleaseStoreFile: File? = if (hasAllReleaseSigning) {
    val rawPath = releaseStoreFile!!
    val file = if (rawPath.startsWith("~/")) {
        File(System.getProperty("user.home"), rawPath.removePrefix("~/"))
    } else {
        rootProject.file(rawPath)
    }
    if (!file.isFile) {
        throw GradleException("Release keystore file not found or not a regular file: ${file.absolutePath}")
    }
    file
} else {
    null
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

    signingConfigs {
        if (hasAllReleaseSigning) {
            create("release") {
                storeFile = resolvedReleaseStoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasAllReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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
