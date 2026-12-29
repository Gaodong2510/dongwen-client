package cc.dongwen.dongwen

import android.app.PictureInPictureParams
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.util.Rational
import android.view.Display
import android.view.PixelCopy
import android.view.WindowManager
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pipChannel: MethodChannel? = null
    private var autoPipEnabled: Boolean = false
    private var pipAspectWidth: Int = 16
    private var pipAspectHeight: Int = 9

    /**
     * 刷新率策略：
     * - 浏览 / 列表等非播放界面：同分辨率下的最高刷新率（原有行为）
     * - 播放页（含画中画）：由 Dart 侧按视频帧率选出的播放模式；未选出前回落到 60Hz
     * 用计数而不是布尔值，避免切集 / 重建播放页时旧页面的 dispose 把新页面的播放模式覆盖掉。
     */
    private var playbackRefreshHolders: Int = 0
    private var playbackModeId: Int = 0
    private var hdrColorModeRequested: Boolean = false
    private var danmakuMaskEngine: DanmakuMaskEngine? = null
    private var pixelCopyThread: HandlerThread? = null
    private var pixelCopyHandler: Handler? = null
    private var windowCopyBitmap: Bitmap? = null
    private var windowCopyPixels: IntArray? = null
    private var windowCopyInFlight: Boolean = false

    private fun getOrCreateDanmakuMaskEngine(): DanmakuMaskEngine {
        return danmakuMaskEngine ?: DanmakuMaskEngine(applicationContext).also {
            danmakuMaskEngine = it
        }
    }

    private fun getOrCreatePixelCopyHandler(): Handler? {
        if (isFinishing || isDestroyed) return null
        val existingThread = pixelCopyThread
        val existingHandler = pixelCopyHandler
        if (existingThread != null && existingThread.isAlive && existingHandler != null) {
            return existingHandler
        }
        val thread = HandlerThread("dongwen-pixelcopy").apply { start() }
        pixelCopyThread = thread
        return Handler(thread.looper).also { pixelCopyHandler = it }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 注册 AndroidX Media3 (ExoPlayer + SurfaceView + Jellyfin FFmpeg 音频解码) 原生播放器视图
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "dongwen/exo_surface",
            DongwenExoPlayerViewFactory(flutterEngine.dartExecutor.binaryMessenger)
        )

        // 注册 Android 原生画中画（PiP）通道
        pipChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dongwen/pip"
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "isSupported" -> {
                        val supported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
                        result.success(supported)
                    }
                    "setAutoEnter" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        val w = call.argument<Int>("width") ?: 16
                        val h = call.argument<Int>("height") ?: 9
                        autoPipEnabled = enabled
                        if (w > 0 && h > 0) {
                            pipAspectWidth = w
                            pipAspectHeight = h
                        }
                        applyPipParams()
                        result.success(true)
                    }
                    "enterPip" -> {
                        val w = call.argument<Int>("width") ?: pipAspectWidth
                        val h = call.argument<Int>("height") ?: pipAspectHeight
                        if (w > 0 && h > 0) {
                            pipAspectWidth = w
                            pipAspectHeight = h
                        }
                        result.success(enterPipInternal())
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // 应用内更新通道（读取设备 ABI、检查未知来源安装权限、调起系统安装器）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dongwen/updater"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getSupportedAbis" -> {
                    result.success(Build.SUPPORTED_ABIS.toList())
                }
                "canRequestPackageInstalls" -> {
                    val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(allowed)
                }
                "openInstallPermissionSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                        }
                        result.success(true)
                    } catch (e: Throwable) {
                        result.error("SETTINGS_ERROR", e.message, null)
                    }
                }
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_ARGS", "APK path is empty", null)
                        return@setMethodCallHandler
                    }
                    val file = File(path)
                    if (!file.exists() || !file.isFile) {
                        result.error("NOT_FOUND", "APK file does not exist", null)
                        return@setMethodCallHandler
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !packageManager.canRequestPackageInstalls()
                    ) {
                        result.success("needs_permission")
                        return@setMethodCallHandler
                    }
                    try {
                        val uri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            file
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(intent)
                        result.success("launched")
                    } catch (e: Throwable) {
                        result.error("INSTALL_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 播放页显示控制通道（刷新率匹配、HDR 峰值高亮模式、屏幕常亮唤醒锁、播放窗口亮度调节）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dongwen/display"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "enterPlayback" -> {
                    playbackRefreshHolders++
                    playbackModeId = 0
                    try {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } catch (_: Throwable) {}
                    applyRefreshRatePolicy()
                    applyHdrColorModePolicy()
                    result.success(displayModesInfo())
                }
                "setPlaybackMode" -> {
                    val modeId = call.argument<Int>("modeId") ?: 0
                    if (playbackRefreshHolders > 0) {
                        playbackModeId = modeId
                        applyRefreshRatePolicy()
                    }
                    result.success(true)
                }
                "getDisplayModes" -> result.success(displayModesInfo())
                "setHdrColorMode" -> {
                    hdrColorModeRequested = call.argument<Boolean>("enabled") ?: false
                    applyHdrColorModePolicy()
                    result.success(true)
                }
                "getScreenBrightness" -> {
                    result.success(readEffectiveBrightness())
                }
                "setScreenBrightness" -> {
                    val b = call.argument<Number>("brightness")?.toFloat() ?: -1f
                    if (playbackRefreshHolders > 0 || b < 0f) {
                        setWindowBrightness(b)
                    }
                    result.success(true)
                }
                "exitPlayback" -> {
                    if (playbackRefreshHolders > 0) playbackRefreshHolders--
                    if (playbackRefreshHolders == 0) {
                        playbackModeId = 0
                        hdrColorModeRequested = false
                        try {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } catch (_: Throwable) {}
                        setWindowBrightness(-1f)
                    }
                    applyHdrColorModePolicy()
                    applyRefreshRatePolicy()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 弹幕端侧 AI 防挡脸通道（LiteRT + DeepLabV3 离线人物轮廓分割 + EXO SurfaceView / Window PixelCopy）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dongwen/danmaku_mask"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isAiSupported" -> {
                    val ok = getOrCreateDanmakuMaskEngine().hasModelAsset()
                    result.success(ok)
                }
                "segmentRgba" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val width = call.argument<Int>("width") ?: 0
                    val height = call.argument<Int>("height") ?: 0
                    val rowStride = call.argument<Int>("rowStride") ?: (width * 4)
                    if (bytes == null || width <= 0 || height <= 0) {
                        result.success(mapOf("hasPerson" to false, "error" to "invalid_args"))
                        return@setMethodCallHandler
                    }
                    getOrCreateDanmakuMaskEngine().segmentRgbaAsync(bytes, width, height, rowStride) { payload ->
                        runCatching { result.success(payload) }
                    }
                }
                "captureExoAndSegment" -> {
                    val viewId = call.argument<Int>("viewId") ?: -1
                    val width = call.argument<Int>("width") ?: 256
                    val height = call.argument<Int>("height") ?: 144
                    val exoView = DongwenExoPlayerView.find(viewId)
                    val copyHandler = getOrCreatePixelCopyHandler()
                    if (exoView == null || copyHandler == null) {
                        result.success(mapOf("hasPerson" to false, "error" to "exo_view_not_found"))
                        return@setMethodCallHandler
                    }
                    val replied = AtomicBoolean(false)
                    fun replyOnce(payload: Map<String, Any?>) {
                        if (replied.compareAndSet(false, true)) {
                            runOnUiThread { runCatching { result.success(payload) } }
                        }
                    }
                    exoView.captureSurfaceFrame(width, height, copyHandler) { pixels, w, h ->
                        if (pixels == null || w <= 0 || h <= 0 || isFinishing || isDestroyed) {
                            replyOnce(mapOf("hasPerson" to false, "frameBlack" to true))
                            return@captureSurfaceFrame
                        }
                        getOrCreateDanmakuMaskEngine().segmentArgbPixelsAsync(pixels, w, h) { payload ->
                            replyOnce(payload)
                        }
                    }
                }
                "captureWindowAndSegment" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                        result.success(mapOf("hasPerson" to false, "error" to "api_below_26"))
                        return@setMethodCallHandler
                    }
                    if (isFinishing || isDestroyed || windowCopyInFlight) {
                        result.success(mapOf("hasPerson" to false, "frameBlack" to true))
                        return@setMethodCallHandler
                    }
                    val win = window
                    val decor = win?.decorView
                    val vw = decor?.width ?: 0
                    val vh = decor?.height ?: 0
                    val copyHandler = getOrCreatePixelCopyHandler()
                    if (win == null || decor == null || !decor.isAttachedToWindow || vw <= 0 || vh <= 0 || copyHandler == null) {
                        result.success(mapOf("hasPerson" to false, "frameBlack" to true))
                        return@setMethodCallHandler
                    }
                    val targetW: Int
                    val targetH: Int
                    if (vw >= vh) {
                        targetW = 256
                        targetH = (256f * vh.toFloat() / vw.toFloat()).roundToInt().coerceIn(96, 256)
                    } else {
                        targetH = 256
                        targetW = (256f * vw.toFloat() / vh.toFloat()).roundToInt().coerceIn(96, 256)
                    }
                    // 复用单张低分辨率 Bitmap，彻底消除每秒多次创建/回收 Bitmap 引起的 GC 抖动与原生内存碎片
                    val existing = windowCopyBitmap
                    val bitmap = if (existing != null && !existing.isRecycled && existing.width == targetW && existing.height == targetH) {
                        existing
                    } else {
                        runCatching { existing?.recycle() }
                        windowCopyBitmap = null
                        try {
                            Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888).also {
                                windowCopyBitmap = it
                            }
                        } catch (_: Throwable) {
                            result.success(mapOf("hasPerson" to false, "error" to "bitmap_oom"))
                            return@setMethodCallHandler
                        }
                    }
                    val pixelCount = targetW * targetH
                    val reusablePixels = windowCopyPixels?.takeIf { it.size == pixelCount }
                        ?: IntArray(pixelCount).also { windowCopyPixels = it }
                    val replied = AtomicBoolean(false)
                    fun replyOnce(payload: Map<String, Any?>) {
                        if (replied.compareAndSet(false, true)) {
                            runOnUiThread {
                                windowCopyInFlight = false
                                runCatching { result.success(payload) }
                            }
                        }
                    }
                    windowCopyInFlight = true
                    try {
                        PixelCopy.request(
                            win,
                            bitmap,
                            { copyResult ->
                                if (copyResult == PixelCopy.SUCCESS && !isFinishing && !isDestroyed && !bitmap.isRecycled) {
                                    try {
                                        bitmap.getPixels(reusablePixels, 0, targetW, 0, 0, targetW, targetH)
                                        val snapshotPixels = reusablePixels.copyOf()
                                        getOrCreateDanmakuMaskEngine().segmentArgbPixelsAsync(
                                            snapshotPixels,
                                            targetW,
                                            targetH
                                        ) { payload ->
                                            replyOnce(payload)
                                        }
                                    } catch (e: Throwable) {
                                        replyOnce(mapOf("hasPerson" to false, "error" to "pixel_read: ${e.javaClass.simpleName}"))
                                    }
                                } else {
                                    replyOnce(
                                        mapOf(
                                            "hasPerson" to false,
                                            "frameBlack" to true,
                                            "copyResult" to copyResult
                                        )
                                    )
                                }
                            },
                            copyHandler
                        )
                    } catch (e: Throwable) {
                        replyOnce(
                            mapOf(
                                "hasPerson" to false,
                                "error" to "pixelcopy: ${e.javaClass.simpleName}: ${e.message}"
                            )
                        )
                    }
                }
                "reset" -> {
                    danmakuMaskEngine?.resetTemporalState()
                    result.success(true)
                }
                "release" -> {
                    danmakuMaskEngine?.releaseModelOnly()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        danmakuMaskEngine?.close()
        danmakuMaskEngine = null
        pixelCopyThread?.quitSafely()
        pixelCopyThread = null
        pixelCopyHandler = null
        windowCopyInFlight = false
        runCatching { windowCopyBitmap?.recycle() }
        windowCopyBitmap = null
        windowCopyPixels = null
        super.onDestroy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyRefreshRatePolicy()
    }

    override fun onResume() {
        super.onResume()
        // 仍在播放页（含从画中画返回）时保持播放刷新率、HDR 色彩空间与常亮锁，不被桌面默认覆盖
        applyRefreshRatePolicy()
        applyHdrColorModePolicy()
        if (playbackRefreshHolders > 0) {
            try {
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } catch (_: Throwable) {}
        }
    }

    private fun applyHdrColorModePolicy() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            val wantHdr = playbackRefreshHolders > 0 && hdrColorModeRequested
            val targetMode = if (wantHdr) {
                ActivityInfo.COLOR_MODE_HDR
            } else {
                ActivityInfo.COLOR_MODE_DEFAULT
            }
            if (window.colorMode != targetMode) {
                window.colorMode = targetMode
            }
            if (Build.VERSION.SDK_INT >= 35) {
                val lp = window.attributes
                if (lp.desiredHdrHeadroom != 0.0f) {
                    lp.desiredHdrHeadroom = 0.0f
                    window.attributes = lp
                }
            }
        } catch (_: Throwable) {
            // 部分定制系统或非 HDR 显示器不支持切换窗口色彩模式，安全忽略
        }
    }

    private fun readEffectiveBrightness(): Double {
        try {
            val winB = window.attributes.screenBrightness
            if (winB >= 0f) {
                return winB.coerceIn(0.01f, 1.0f).toDouble()
            }
            runCatching {
                val flt = Settings.System.getFloat(contentResolver, "screen_brightness_float")
                if (flt.isFinite() && flt in 0.0f..1.0f) {
                    return flt.coerceIn(0.02f, 1.0f).toDouble()
                }
            }
            val raw = Settings.System.getInt(
                contentResolver,
                Settings.System.SCREEN_BRIGHTNESS,
                128
            )
            val maxScale = when {
                raw > 2047 -> 4095.0
                raw > 1023 -> 2047.0
                raw > 255 -> 1023.0
                else -> 255.0
            }
            return (raw.toDouble() / maxScale).coerceIn(0.02, 1.0)
        } catch (_: Throwable) {
            return 0.5
        }
    }

    private fun setWindowBrightness(brightness: Float) {
        try {
            val lp = window.attributes
            lp.screenBrightness = if (brightness < 0f) {
                WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            } else {
                brightness.coerceIn(0.01f, 1.0f)
            }
            window.attributes = lp
        } catch (_: Throwable) {
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Android 8–11 兜底自动进入画中画（Android 12+ 已通过 setAutoEnterEnabled 无缝接管）
        if (autoPipEnabled && Build.VERSION.SDK_INT in Build.VERSION_CODES.O until Build.VERSION_CODES.S) {
            enterPipInternal()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipChannel?.invokeMethod("onPipChanged", isInPictureInPictureMode)
    }

    private fun clampedAspectRatio(w: Int, h: Int): Rational {
        val safeW = if (w > 0) w else 16
        val safeH = if (h > 0) h else 9
        val ratio = safeW.toDouble() / safeH.toDouble()
        return when {
            ratio > 2.38 -> Rational(238, 100)
            ratio < 0.42 -> Rational(42, 100)
            else -> Rational(safeW, safeH)
        }
    }

    private fun applyPipParams() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return
        try {
            val builder = PictureInPictureParams.Builder()
                .setAspectRatio(clampedAspectRatio(pipAspectWidth, pipAspectHeight))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setAutoEnterEnabled(autoPipEnabled)
                builder.setSeamlessResizeEnabled(true)
            }
            setPictureInPictureParams(builder.build())
        } catch (_: Throwable) {
            // 部分定制系统在非活跃态不允许更新 PiP 参数，安全忽略
        }
    }

    private fun enterPipInternal(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return false
        return try {
            val builder = PictureInPictureParams.Builder()
                .setAspectRatio(clampedAspectRatio(pipAspectWidth, pipAspectHeight))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setAutoEnterEnabled(autoPipEnabled)
                builder.setSeamlessResizeEnabled(true)
            }
            enterPictureInPictureMode(builder.build())
        } catch (_: Throwable) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun activeDisplayOrNull(): Display? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display ?: windowManager.defaultDisplay
        } else {
            windowManager.defaultDisplay
        }
    } catch (_: Throwable) {
        null
    }

    /** 当前分辨率下的可用显示模式，供 Dart 侧按视频帧率挑选 */
    @Suppress("DEPRECATION")
    private fun displayModesInfo(): Map<String, Any> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return emptyMap()
        return try {
            val d = activeDisplayOrNull() ?: return emptyMap()
            val current = d.mode
            val modes = d.supportedModes
                .filter {
                    it.physicalWidth == current.physicalWidth &&
                        it.physicalHeight == current.physicalHeight
                }
                .map {
                    mapOf(
                        "modeId" to it.modeId,
                        "refreshRate" to it.refreshRate.toDouble()
                    )
                }
            mapOf("currentModeId" to current.modeId, "modes" to modes)
        } catch (_: Throwable) {
            emptyMap()
        }
    }

    private fun applyRefreshRatePolicy() {
        if (playbackRefreshHolders > 0) {
            applyPlaybackRefreshRate()
        } else {
            enableHighRefreshRate()
        }
    }

    @Suppress("DEPRECATION")
    private fun applyPlaybackRefreshRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val d = activeDisplayOrNull() ?: return
            val current = d.mode
            val sameRes = d.supportedModes.filter {
                it.physicalWidth == current.physicalWidth &&
                    it.physicalHeight == current.physicalHeight
            }
            val target = sameRes.firstOrNull { playbackModeId != 0 && it.modeId == playbackModeId }
                // 尚未拿到视频帧率 / 模式失效：回落到最接近 60Hz 且不低于 60Hz 的模式
                ?: sameRes.filter { it.refreshRate >= 59.5f }.minByOrNull { it.refreshRate }
                ?: sameRes.maxByOrNull { it.refreshRate }
            if (target != null && target.modeId != window.attributes.preferredDisplayModeId) {
                val lp = window.attributes
                lp.preferredDisplayModeId = target.modeId
                window.attributes = lp
            }
        } catch (_: Throwable) {
            // Fallback gracefully on devices that restrict display mode switching.
        }
    }

    @Suppress("DEPRECATION")
    private fun enableHighRefreshRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val activeDisplay: Display = activeDisplayOrNull() ?: return
            val current = activeDisplay.mode
            val bestMode = activeDisplay.supportedModes
                .filter {
                    it.physicalWidth == current.physicalWidth &&
                        it.physicalHeight == current.physicalHeight
                }
                .maxByOrNull { it.refreshRate }

            if (bestMode != null &&
                (bestMode.modeId != current.modeId ||
                    bestMode.modeId != window.attributes.preferredDisplayModeId)
            ) {
                val lp = window.attributes
                lp.preferredDisplayModeId = bestMode.modeId
                window.attributes = lp
            }
        } catch (_: Throwable) {
            // Fallback gracefully on devices that restrict display mode switching.
        }
    }
}
