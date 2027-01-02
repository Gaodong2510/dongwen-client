import java.io.File
import java.net.URI
import java.security.MessageDigest

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val danmakuModelAssetsDir = layout.buildDirectory.dir("danmaku-model-assets")
val danmakuModelCacheDir = layout.buildDirectory.dir("danmaku-model-cache")

val downloadDanmakuPersonModel by tasks.registering {
    val outDir = danmakuModelAssetsDir.get().asFile
    val cacheDir = danmakuModelCacheDir.get().asFile
    outputs.dir(outDir)

    doLast {
        // Google MediaPipe 官方 MobileNetV2 DeepLabV3 人物语义分割模型（仅 2.65MB，全标准 TFLite 算子，离线免 GMS）：
        // 专攻影视剧多人/远景/近景人物轮廓分割（class 15 = person），供 Android 弹幕智能防挡脸使用。
        val modelUrl =
            "https://storage.googleapis.com/mediapipe-models/image_segmenter/deeplab_v3/float32/latest/deeplab_v3.tflite"
        val expectedSha256 = "ff36e24d40547fe9e645e2f4e8745d1876d6e38b332d39a82f0bf0f5d1d561b3"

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
        val cachedFile = File(cacheDir, "deeplab_v3.tflite")
        if (!cachedFile.exists() || sha256Hex(cachedFile) != expectedSha256) {
            logger.lifecycle("Downloading DeepLabV3 person segmentation model for anti-face danmaku...")
            val tmp = File(cacheDir, "deeplab_v3.tflite.tmp")
            URI(modelUrl).toURL().openStream().use { input ->
                tmp.outputStream().use { output -> input.copyTo(output) }
            }
            val got = sha256Hex(tmp)
            if (got != expectedSha256) {
                tmp.delete()
                throw GradleException("SHA-256 mismatch for deeplab_v3.tflite: expected $expectedSha256, got $got")
            }
            if (cachedFile.exists()) cachedFile.delete()
            tmp.renameTo(cachedFile)
        }

        val modelsDir = File(outDir, "models")
        modelsDir.mkdirs()
        val target = File(modelsDir, "deeplab_v3.tflite")
        if (!target.exists() || target.length() != cachedFile.length()) {
            cachedFile.copyTo(target, overwrite = true)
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
        applicationId = "cc.dongwen.dongwen"
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    sourceSets {
        getByName("main") {
            assets.srcDir(danmakuModelAssetsDir.get().asFile)
        }
    }

    androidResources {
        noCompress += "tflite"
    }

    packaging {
        jniLibs {
            useLegacyPackaging = false
            pickFirsts += "**/libc++_shared.so"
            pickFirsts += "**/libavcodec.so"
            pickFirsts += "**/libavformat.so"
            pickFirsts += "**/libavutil.so"
            pickFirsts += "**/libswresample.so"
            pickFirsts += "**/libswscale.so"
        }
    }

    signingConfigs {
        getByName("debug") {
            enableV1Signing = true
            enableV2Signing = true
            enableV3Signing = true
            enableV4Signing = false
        }
        create("release") {
            val ksPath = System.getenv("ANDROID_KEYSTORE_PATH")
            val ksPass = System.getenv("ANDROID_KEYSTORE_PASSWORD")
            val kAlias = System.getenv("ANDROID_KEY_ALIAS")
            val kPass = System.getenv("ANDROID_KEY_PASSWORD")
            if (!ksPath.isNullOrBlank() && File(ksPath).exists()) {
                storeFile = File(ksPath)
                storePassword = ksPass ?: ""
                keyAlias = kAlias ?: "dongwen"
                keyPassword = kPass ?: ksPass ?: ""
            }
            enableV1Signing = true
            enableV2Signing = true
            enableV3Signing = true
            enableV4Signing = false
        }
    }

    buildTypes {
        release {
            val ksPath = System.getenv("ANDROID_KEYSTORE_PATH")
            signingConfig = if (!ksPath.isNullOrBlank() && File(ksPath).exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

dependencies {
    implementation("androidx.annotation:annotation:1.9.1")
    // LiteRT 1.4.2：全 ABI 原生 16KB ELF 页对齐、免 GMS 离线 XNNPACK 加速，供端侧 AI 弹幕防挡脸推理
    implementation("com.google.ai.edge.litert:litert:1.4.2")
}

tasks.named("preBuild") {
    dependsOn(downloadDanmakuPersonModel)
}

tasks.matching { it.name.startsWith("merge") && it.name.endsWith("Assets") }.configureEach {
    dependsOn(downloadDanmakuPersonModel)
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
