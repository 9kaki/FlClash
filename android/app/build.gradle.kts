import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val localProperties = Properties().apply {
    val localPropertiesFile = rootProject.file("local.properties")
    if (localPropertiesFile.exists()) {
        localPropertiesFile.inputStream().use { load(it) }
    }
}

// key.properties is gitignored and is ours alone. local.properties belongs to
// the Flutter tool, which rewrites it on every build, so anything appended
// there survives only until the next flutter command.
val keyProperties = Properties().apply {
    val keyPropertiesFile = rootProject.file("key.properties")
    if (keyPropertiesFile.exists()) {
        keyPropertiesFile.inputStream().use { load(it) }
    }
}

val releaseStoreFile = file(
    keyProperties.getProperty("storeFile")
        ?: localProperties.getProperty("storeFile")
        ?: "keystore.jks",
)
val releaseStorePassword = keyProperties.getProperty("storePassword")
    ?: localProperties.getProperty("storePassword")
val releaseKeyAlias = keyProperties.getProperty("keyAlias")
    ?: localProperties.getProperty("keyAlias")
val releaseKeyPassword = keyProperties.getProperty("keyPassword")
    ?: localProperties.getProperty("keyPassword")
val hasReleaseSigning = releaseStoreFile.exists() &&
    releaseStorePassword != null &&
    releaseKeyAlias != null &&
    releaseKeyPassword != null

if (releaseStoreFile.exists() && !hasReleaseSigning) {
    logger.warn(
        "Found ${releaseStoreFile.name} but not a complete signing config " +
            "(storePassword/keyAlias/keyPassword); falling back to the debug " +
            "key and the .dev package id.",
    )
}

/// `flutter build --dart-define[-from-file]` reaches Gradle as one base64 list,
/// and APP_ENV is the same value that decides the PRE banner in Dart. A build
/// that is not stable carries it in the package id too, so it installs beside a
/// release instead of over it.
fun parseDartDefines(raw: String?): Map<String, String> {
    if (raw.isNullOrEmpty()) return emptyMap()
    return raw.split(",").mapNotNull { entry ->
        runCatching {
            String(Base64.getDecoder().decode(entry), Charsets.UTF_8)
        }.getOrNull()
    }.mapNotNull { pair ->
        val separator = pair.indexOf('=')
        if (separator <= 0) null
        else pair.substring(0, separator) to pair.substring(separator + 1)
    }.toMap()
}

val dartDefines = parseDartDefines(project.findProperty("dart-defines") as String?)
val appEnv = dartDefines["APP_ENV"] ?: "pre"

android {
    namespace = "com.follow.clash"
    compileSdk = libs.versions.compileSdk.get().toInt()
    ndkVersion = libs.versions.ndkVersion.get()

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.follow.myclash"
        minSdk = flutter.minSdkVersion
        targetSdk = libs.versions.targetSdk.get().toInt()
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    buildTypes {
        debug {
            isMinifyEnabled = false
            applicationIdSuffix = ".dev"
        }

        release {
            isMinifyEnabled = true
            isShrinkResources = true
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            } else {
                signingConfig = signingConfigs.getByName("debug")
            }
            // An unsigned build keeps the .dev id; every build that is not
            // stable adds .pre, so a pre apk and a release apk coexist.
            val suffixes = buildList {
                if (!hasReleaseSigning) add("dev")
                if (appEnv != "stable") add("pre")
            }
            if (suffixes.isNotEmpty()) {
                applicationIdSuffix = suffixes.joinToString(".", prefix = ".")
            }

            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    sourceSets {
        // Unit tests live under android/tests/ instead of each module's src/test.
        getByName("test").java.setSrcDirs(listOf("../tests/app"))
        getByName("test").kotlin.setSrcDirs(listOf("../tests/app"))
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation(project(":service"))
    implementation(project(":common"))
    implementation(project(":core"))
    implementation(libs.core.splashscreen)
    implementation(libs.gson)
    implementation(libs.smali.dexlib2) {
        exclude(group = "com.google.guava", module = "guava")
    }
    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}
