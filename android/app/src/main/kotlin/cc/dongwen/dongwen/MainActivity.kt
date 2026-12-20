package cc.dongwen.dongwen

import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.Display
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pipChannel: MethodChannel? = null
    private var autoPipEnabled: Boolean = false
    private var pipAspectWidth: Int = 16
    private var pipAspectHeight: Int = 9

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
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableHighRefreshRate()
    }

    override fun onResume() {
        super.onResume()
        enableHighRefreshRate()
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
    private fun enableHighRefreshRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val activeDisplay: Display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display ?: windowManager.defaultDisplay
            } else {
                windowManager.defaultDisplay
            }
            val current = activeDisplay.mode
            val bestMode = activeDisplay.supportedModes
                .filter {
                    it.physicalWidth == current.physicalWidth &&
                        it.physicalHeight == current.physicalHeight
                }
                .maxByOrNull { it.refreshRate }

            if (bestMode != null && bestMode.modeId != current.modeId) {
                val lp = window.attributes
                lp.preferredDisplayModeId = bestMode.modeId
                window.attributes = lp
            }
        } catch (_: Throwable) {
            // Fallback gracefully on devices that restrict display mode switching.
        }
    }
}
