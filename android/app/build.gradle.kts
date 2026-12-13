import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 签名配置：默认读取 android/key.properties（本地文件，已被 .gitignore 忽略）。
// 也可指向保存在仓库外的配置（推荐：密钥库不随仓库分发），二选一：
//   ~/.gradle/gradle.properties 中写：wflanchat.keyProperties=/abs/path/android/key.properties
//   或环境变量：export WFLANCHAT_KEY_PROPERTIES=/abs/path/android/key.properties
// 找不到配置时 release 构建会回退到 debug 签名，仅供本地测试，禁止用于发布。
val externalKeyPropertiesPath =
    (project.findProperty("wflanchat.keyProperties") as String?)?.takeIf { it.isNotBlank() }
        ?: System.getenv("WFLANCHAT_KEY_PROPERTIES")?.takeIf { it.isNotBlank() }

val keystoreProperties = Properties()
val keystorePropertiesFile =
    externalKeyPropertiesPath?.let { file(it) } ?: rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "cn.wildfirechat.lanchat"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "cn.wildfirechat.lanchat"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // 开源仓库不包含签名密钥：只有存在 android/key.properties 时才启用 release 签名，
    // 否则回退到 debug 签名（仅供本地测试，切勿用于发布）。
    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = keystoreProperties["storeFile"]?.let { file(it) }
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                project.logger.warn(
                    "android/key.properties 不存在：release 包将使用 debug 签名，仅供本地测试，禁止用于发布。"
                )
                signingConfigs.getByName("debug")
            }
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}

flutter {
    source = "../.."
}
