plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Probe-only knobs (not part of the product app config):
//  -PprobeTargetSdk=35|36          -> overrides targetSdk for this probe build
//  -PprobeJniLibs=<dir> (or env PROBE_JNI_LIBS) -> extra jniLibs dir holding PRoot ELFs.
// Those binaries are never committed; see ../fetch-exec.sh.
val probeJniLibs: String? =
    (project.findProperty("probeJniLibs") as String?) ?: System.getenv("PROBE_JNI_LIBS")
val probeTargetSdk: Int =
    (project.findProperty("probeTargetSdk") as String?)?.toInt() ?: flutter.targetSdkVersion.toInt()

android {
    namespace = "dev.legado.probe.legado_probe"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    sourceSets.getByName("main") {
        if (!probeJniLibs.isNullOrBlank()) {
            jniLibs.srcDirs(probeJniLibs)
        }
    }

    packaging {
        // Needed so PRoot/loader are extracted (executable) into nativeLibraryDir.
        jniLibs.useLegacyPackaging = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.legado.probe.legado_probe"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = probeTargetSdk
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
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

flutter {
    source = "../.."
}
