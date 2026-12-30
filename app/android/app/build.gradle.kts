import java.net.URI
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Debug builds stay local. Only a release task requires upload credentials.
val uploadProperties = Properties()
val uploadFile = rootProject.file("key.properties")
if (uploadFile.isFile) uploadFile.inputStream().use { uploadProperties.load(it) }
val uploadKey = uploadProperties.getProperty("storeFile")?.takeIf { it.isNotBlank() }?.let { file(it) }
val defineList = providers.gradleProperty("dart-defines").orNull.orEmpty()
val productionOrigin = defineList.split(",").mapNotNull {
    runCatching { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }.getOrNull()
}.filter { it.startsWith("AIRWAY_API_BASE_URL=") }.singleOrNull()?.substringAfter("=")

tasks.register("validateAirwayRelease") {
    val keyPresent = uploadKey?.isFile == true &&
        listOf("keyAlias", "storePassword", "keyPassword").all { !uploadProperties.getProperty(it).isNullOrBlank() }
    val debugKey = uploadKey?.name.equals("debug.keystore", true) ||
        uploadProperties.getProperty("keyAlias").equals("androiddebugkey", true)
    val origin = productionOrigin
    doLast {
        check(keyPresent && !debugKey) {
            "Configure a private upload keystore in android/key.properties. Debug signing is disabled for release."
        }
        val uri = origin?.let { runCatching { URI(it) }.getOrNull() }
        val host = uri?.host.orEmpty().lowercase()
        check(uri != null && uri.scheme == "https" && uri.rawPath.isEmpty() &&
            uri.userInfo == null && uri.query == null && uri.fragment == null &&
            host.contains(".") && host.last().isLetter() &&
            listOf(".local", ".localhost", ".test", ".invalid", ".example", ".internal").none { host.endsWith(it) }
        ) { "Build with --dart-define=AIRWAY_API_BASE_URL=https://<your-public-api-host> (no path or trailing slash)." }
    }
}

tasks.matching { it.name == "preReleaseBuild" }.configureEach {
    dependsOn("validateAirwayRelease")
}

android {
    namespace = "com.airwayservices.airway"
    compileSdk = maxOf(36, flutter.compileSdkVersion)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.airwayservices.airway"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Firebase Messaging 17 requires Android API 24 or newer.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = maxOf(36, flutter.targetSdkVersion)
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("upload") {
            storeFile = uploadKey
            storePassword = uploadProperties.getProperty("storePassword")
            keyAlias = uploadProperties.getProperty("keyAlias")
            keyPassword = uploadProperties.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("upload")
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
