import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Android FCM is optional for self-hosted builds. Keep google-services.json
// outside public source control; when it is present locally, this enables the
// generated Firebase resources needed by firebase_messaging.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

val releaseKeyPropertiesFile = rootProject.file("key.properties")
val releaseKeyProperties = Properties()
val hasReleaseKeyProperties = releaseKeyPropertiesFile.exists()

if (hasReleaseKeyProperties) {
    releaseKeyPropertiesFile.inputStream().use { releaseKeyProperties.load(it) }
}

fun signingValue(name: String, envName: String): String? =
    (releaseKeyProperties.getProperty(name) ?: System.getenv(envName))
        ?.trim()
        ?.takeIf { it.isNotEmpty() }

val releaseStoreFile = signingValue("storeFile", "HESTIA_ANDROID_STORE_FILE")
val releaseStorePassword =
    signingValue("storePassword", "HESTIA_ANDROID_STORE_PASSWORD")
val releaseKeyAlias = signingValue("keyAlias", "HESTIA_ANDROID_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "HESTIA_ANDROID_KEY_PASSWORD")
val hasCompleteReleaseSigning =
    hasReleaseKeyProperties &&
        releaseStoreFile != null &&
        releaseStorePassword != null &&
        releaseKeyAlias != null &&
        releaseKeyPassword != null

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
android {
    namespace = "com.example.hestia"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    signingConfigs {
        if (hasCompleteReleaseSigning) {
            create("release") {
                storeFile = file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    defaultConfig {
        applicationId = "site.hestiachat.app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            ndk {
                debugSymbolLevel = "NONE"
            }
            if (hasCompleteReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
}

gradle.taskGraph.whenReady {
    val releaseTaskRequested = allTasks.any { task ->
        val name = task.name.lowercase()
        name.contains("release") &&
            (name.startsWith("assemble") ||
                name.startsWith("bundle") ||
                name.startsWith("package"))
    }
    if (releaseTaskRequested && !hasReleaseKeyProperties) {
        throw GradleException("Missing android/key.properties for release signing")
    }
    if (releaseTaskRequested && hasReleaseKeyProperties && !hasCompleteReleaseSigning) {
        throw GradleException(
            "Incomplete android/key.properties for release signing. " +
                "Required keys: storeFile, storePassword, keyAlias, keyPassword"
        )
    }
}


flutter {
    source = "../.."
}
