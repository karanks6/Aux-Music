import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val signingProperties = Properties()
val signingPropertiesFile = rootProject.file("key.properties")
if (signingPropertiesFile.isFile) {
    signingPropertiesFile.inputStream().use { signingProperties.load(it) }
}
fun signingValue(property: String, environment: String): String? =
    providers.environmentVariable(environment).orNull ?: signingProperties.getProperty(property)

val releaseKeystore = signingValue("storeFile", "AUX_KEYSTORE_FILE")?.let { rootProject.file(it) }
val releaseStorePassword = signingValue("storePassword", "AUX_KEYSTORE_PASSWORD")
val releaseAlias = signingValue("keyAlias", "AUX_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "AUX_KEY_PASSWORD")

val checkReleaseSigning = tasks.register("checkReleaseSigning") {
    doLast {
        if (releaseKeystore?.isFile != true ||
            listOf(releaseStorePassword, releaseAlias, releaseKeyPassword).any { it.isNullOrBlank() }) {
            throw GradleException("Configure Android release signing in android/key.properties or the AUX signing environment variables documented in README.md.")
        }
    }
}
tasks.matching { it.name == "preReleaseBuild" }.configureEach { dependsOn(checkReleaseSigning) }

android {
    namespace = "com.auxmusic.aux_music"
    compileSdk = flutter.compileSdkVersion

    // Required by audio_service, firebase_auth, firebase_core, just_audio, etc.
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        applicationId = "com.auxmusic.aux_music"
        // firebase-auth 23.x requires minSdk 23
        minSdk = 23
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // Required by node_flutter: limits ABI architectures to those
        // that the embedded Node.js runtime has native libs for.
        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64")
        }
    }

    signingConfigs {
        create("release") {
            storeFile = releaseKeystore
            storePassword = releaseStorePassword
            keyAlias = releaseAlias
            keyPassword = releaseKeyPassword
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

flutter {
    source = "../.."
}
