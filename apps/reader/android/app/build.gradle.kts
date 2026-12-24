import java.io.FileInputStream
import java.util.Properties
import javax.inject.Inject
import org.gradle.process.ExecOperations

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 内嵌原生 Node CLI 运行器：由 scripts/dsh/android_node/build_android_node.py 自动下载/校验并编译，
// 产物写入构建目录（不入库），离线构建复用已校验缓存。
val embeddedNodeJniDir = layout.buildDirectory.dir("generated/embeddedNode/jniLibs")
val embeddedNodeAssetsDir = layout.buildDirectory.dir("generated/embeddedNode/assets")
val embeddedNodeScript = rootProject.file("../../../scripts/dsh/android_node/build_android_node.py")
val embeddedNodePython = providers.environmentVariable("LEGADO_PYTHON").orNull
    ?: if (System.getProperty("os.name").lowercase().contains("win")) "python" else "python3"

// 仅在 key.properties 存在且四个字段齐全时启用正式签名；否则回退 debug 签名。
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseSigning = if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
    listOf("storeFile", "storePassword", "keyAlias", "keyPassword").all {
        !keystoreProperties.getProperty(it).isNullOrBlank()
    }
} else {
    false
}

android {
    namespace = "dev.example.legado_cross"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.example.legado_cross"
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

    signingConfigs {
        // 正式密钥缺失时不创建 release 签名，避免阻断 debug/本地验收构建。
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                // storeFile 支持绝对路径或相对 android 工程根目录的路径。
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // TODO: 配置真实签名后发布；key.properties 与 keystore 不入库。
            // 缺少 key.properties 时回退 debug 签名，仅供本地验收，产物不可发布。
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }

    // 内嵌原生 Node CLI 运行器（liblegado_node.so + libnode.so + libc++_shared.so）
    // 以未压缩方式提取到 nativeLibraryDir，保证只读安装且可执行。
    packaging {
        jniLibs {
            useLegacyPackaging = true
            // liblegado_node.so 是 PIE 可执行入口，保留原始符号不做 strip。
            keepDebugSymbols += "**/liblegado_node.so"
        }
    }

}

abstract class BuildEmbeddedNodeTask : DefaultTask() {
    @get:InputFile
    abstract val script: RegularFileProperty

    @get:Input
    abstract val python: Property<String>

    @get:OutputDirectory
    abstract val jniDir: DirectoryProperty

    @get:OutputDirectory
    abstract val assetsDir: DirectoryProperty

    @get:Inject
    abstract val execOperations: ExecOperations

    @TaskAction
    fun build() {
        execOperations.exec {
            commandLine(
                python.get(),
                script.get().asFile.absolutePath,
                "--out-jni", jniDir.get().asFile.absolutePath,
                "--out-assets", assetsDir.get().asFile.absolutePath,
            )
        }
    }
}

val buildEmbeddedNode = tasks.register<BuildEmbeddedNodeTask>("buildEmbeddedNode") {
    group = "build"
    description = "下载/校验 nodejs-mobile 并编译 Android 原生 Node CLI 运行器"
    script.set(embeddedNodeScript)
    python.set(embeddedNodePython)
    jniDir.set(embeddedNodeJniDir)
    assetsDir.set(embeddedNodeAssetsDir)
}

androidComponents {
    onVariants { variant ->
        variant.sources.jniLibs?.addGeneratedSourceDirectory(buildEmbeddedNode, BuildEmbeddedNodeTask::jniDir)
        variant.sources.assets?.addGeneratedSourceDirectory(buildEmbeddedNode, BuildEmbeddedNodeTask::assetsDir)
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
    // FileProvider 用于应用内更新 APK 的只读临时授权（androidx.core 为 Flutter 传递依赖，显式声明以保证编译可见）。
    implementation("androidx.core:core:1.13.1")
}
