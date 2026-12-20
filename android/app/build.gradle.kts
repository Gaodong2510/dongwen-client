import java.io.File
import java.net.URI
import java.security.MessageDigest
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val libmpvPlaceboDir = layout.buildDirectory.dir("libmpv-placebo-jniLibs")
val libmpvCacheDir = layout.buildDirectory.dir("libmpv-placebo-cache")

val downloadLibmpvPlacebo by tasks.registering {
    val outDir = libmpvPlaceboDir.get().asFile
    val cacheDir = libmpvCacheDir.get().asFile
    outputs.dir(outDir)

    doLast {
        // Prebuilt Android libmpv v0.41.0 with libplacebo (gpu-next / Dolby Vision RPU)
        // and 16KB ELF page alignment for Android 15/16.
        data class AbiArtifact(val abi: String, val url: String, val sha256: String)
        val artifacts = listOf(
            AbiArtifact(
                abi = "arm64-v8a",
                url = "https://github.com/My-Responsitories/libmpv-android-video-build/releases/download/20260930/default-arm64-v8a.jar",
                sha256 = "f6e11847ae1b7f3c55706881067d34cd119b3ab96f320688dbafc896f14968b1",
            ),
            AbiArtifact(
                abi = "armeabi-v7a",
                url = "https://github.com/My-Responsitories/libmpv-android-video-build/releases/download/20260930/default-armeabi-v7a.jar",
                sha256 = "5a4d42552aaf32967ec1e5dbfdd3ca335ef42bb6dcc631ca99f6827f528f22ab",
            ),
            AbiArtifact(
                abi = "x86_64",
                url = "https://github.com/My-Responsitories/libmpv-android-video-build/releases/download/20260930/default-x86_64.jar",
                sha256 = "83a178be7505152d0627137c9f03a632d217b3eb63b0eef07e4f1b49931cfa83",
            ),
        )

        fun sha256Hex(file: File): String {
            val md = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buf = ByteArray(65536)
                while (true) {
                    val read = input.read(buf)
                    if (read <= 0) break
                    md.update(buf, 0, read)
                }
            }
            return md.digest().joinToString("") { "%02x".format(it) }
        }

        cacheDir.mkdirs()
        outDir.mkdirs()

        for (art in artifacts) {
            val jarFile = File(cacheDir, "libmpv-20260930-${art.abi}.jar")
            if (!jarFile.exists() || sha256Hex(jarFile) != art.sha256) {
                logger.lifecycle("Downloading libmpv (libplacebo/gpu-next) for ${art.abi}...")
                val tmp = File(cacheDir, "libmpv-20260930-${art.abi}.jar.tmp")
                URI(art.url).toURL().openStream().use { input ->
                    tmp.outputStream().use { output -> input.copyTo(output) }
                }
                val got = sha256Hex(tmp)
                if (got != art.sha256) {
                    tmp.delete()
                    throw GradleException("SHA-256 mismatch for ${art.abi}: expected ${art.sha256}, got $got")
                }
                if (jarFile.exists()) jarFile.delete()
                tmp.renameTo(jarFile)
            }

            val abiDir = File(outDir, art.abi)
            abiDir.mkdirs()
            val targetSo = File(abiDir, "libmpv.so")
            ZipFile(jarFile).use { zip ->
                val entry = zip.getEntry("lib/${art.abi}/libmpv.so")
                    ?: throw GradleException("lib/${art.abi}/libmpv.so missing in ${jarFile.name}")
                if (!targetSo.exists() || targetSo.length() != entry.size) {
                    zip.getInputStream(entry).use { input ->
                        targetSo.outputStream().use { output -> input.copyTo(output) }
                    }
                }
            }
        }
    }
}

android {
    namespace = "cc.dongwen.dongwen"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "cc.dongwen.dongwen"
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

    sourceSets {
        getByName("main") {
            jniLibs.srcDir(libmpvPlaceboDir.get().asFile)
        }
    }

    packaging {
        jniLibs {
            pickFirsts += "**/libmpv.so"
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

tasks.named("preBuild") {
    dependsOn(downloadLibmpvPlacebo)
}

tasks.matching { it.name.startsWith("merge") && it.name.endsWith("JniLibFolders") }.configureEach {
    dependsOn(downloadLibmpvPlacebo)
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
