import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 自研独立壳复用主工程的私有发布签名（android/keystore.properties 不入库）。
val ownKeystoreProperties = Properties()
val ownKeystoreFile = rootProject.file("../../android/keystore.properties")
val ownHasReleaseKeystore = ownKeystoreFile.exists()
if (ownHasReleaseKeystore) {
    FileInputStream(ownKeystoreFile).use { ownKeystoreProperties.load(it) }
}
fun ownSigningValue(key: String): String? =
    ownKeystoreProperties.getProperty(key)?.takeIf { it.isNotBlank() }

android {
    namespace = "com.xiaobaokeji.xbp_shell"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.xiaobaokeji.xbp_shell"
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
        if (ownHasReleaseKeystore) {
            create("release") {
                storeFile = file(ownSigningValue("storeFile")!!)
                storePassword = ownSigningValue("storePassword")
                keyAlias = ownSigningValue("keyAlias")
                keyPassword = ownSigningValue("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (ownHasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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
