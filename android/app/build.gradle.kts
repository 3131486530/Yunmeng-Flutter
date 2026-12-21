import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 正式签名信息（密钥库路径与口令）保存在 android/key.properties，该文件不纳入版本控制
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// 签名是否真的可用：既要 key.properties 存在，也要它指向的密钥库文件真实存在。
// 密钥库通常只在 CI 由 Secrets 注入、本地并不存放，缺文件时按“未配置签名”处理，
// 退回调试签名，避免本地一执行构建就因找不到密钥库直接失败。
val releaseKeystoreFile: File? =
    (keystoreProperties["storeFile"] as String?)?.let { file(it) }
val hasReleaseSigning = keystorePropertiesFile.exists() &&
    releaseKeystoreFile != null &&
    releaseKeystoreFile.exists()

// 本次构建的目标架构，由 Flutter 以 -Ptarget-platform 传入（如 android-arm64）
//
// 打包时只保留目标架构的原生库：第三方库与 sqlite3 构建钩子的产物会为所有架构提供二进制文件，
// 而 Flutter 只为目标架构生成引擎，若把缺少引擎的架构一并打进包，对应设备能安装成功
// 却会在启动时崩溃。取值来源为目标平台到 ABI 名称的映射，未取到时不做限制，
// 沿用 Flutter 默认行为。
val abiByTargetPlatform = mapOf(
    "android-arm" to "armeabi-v7a",
    "android-arm64" to "arm64-v8a",
    "android-x64" to "x86_64",
    "android-x86" to "x86",
)
val targetAbis = (project.findProperty("target-platform") as String?)
    ?.split(",")
    ?.mapNotNull { abiByTargetPlatform[it.trim()] }
    ?.takeIf { it.isNotEmpty() }

// 非目标架构的原生库目录，打包时整体排除（兼容库提供的原生库不参与 abiFilters 过滤）
val excludedNativeLibs = targetAbis
    ?.let { abis ->
        abiByTargetPlatform.values.filterNot { abis.contains(it) }.map { "lib/$it/**" }
    }
    .orEmpty()

android {
    namespace = "com.Yunmeng.love"
    // Android 17（API 37）：AGP 9.5 支持的最高 API 级别
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_21
        targetCompatibility = JavaVersion.VERSION_21
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.Yunmeng.love"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = 37
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = releaseKeystoreFile
                storePassword = keystoreProperties["storePassword"] as String
                // 密钥库格式按 key.properties 指定（JKS / PKCS12），未指定时由 Gradle 自行推断
                (keystoreProperties["storeType"] as String?)?.let { storeType = it }
            }
        }
    }

    buildTypes {
        release {
            // 已配置可用的正式签名时使用正式签名，否则回退到调试签名以便在未配置签名的机器上打包测试
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // 永久关闭 R8 代码混淆与资源收缩。
            // 这是自用测试包：混淆换来的体积和防反编译收益有限，代价是构建变慢、
            // 崩溃堆栈与资源名被改写后现场排查困难，历史上还出现过 R8 误裁反射类的事故。
            // 显式写死（而不是依赖 AGP 默认值），避免换 AGP 版本时行为被悄悄改回去。
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }

    packaging {
        resources {
            // 依赖库自带的 LICENSE.txt 只在 META-INF 里重复占位，不参与运行
            excludes += "/META-INF/**/LICENSE.txt"
        }

        jniLibs {
            // 排除非目标架构的原生库目录
            excludes += excludedNativeLibs
        }
    }

}

// Kotlin 编译目标与 Java 保持一致（AGP 9 内置 Kotlin，编译选项由 kotlin.compilerOptions 提供）
kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_21
    }
}

dependencies {
    // 安卓端拉起安装包需要借助 androidx 的 FileProvider 提供 content:// 形式的文件地址
    implementation("androidx.core:core:1.20.0")
}

flutter {
    source = "../.."
}
