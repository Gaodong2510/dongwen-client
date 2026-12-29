package cc.dongwen.dongwen

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.PixelCopy
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import java.util.concurrent.ConcurrentHashMap
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.SubtitleView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class DongwenExoPlayerViewFactory(
    private val messenger: BinaryMessenger
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        return DongwenExoPlayerView(context, messenger, viewId)
    }
}

/**
 * Android 原生 Media3 ExoPlayer 渲染视图：
 * - SurfaceView 硬件直通：支持杜比视界（Profile 5/7/8.1）与 HDR10 原生高亮输出
 * - 集成 org.jellyfin.media3:media3-ffmpeg-decoder：完整软解 DTS / DTS-HD / TrueHD / AC3 / EAC3 / FLAC
 * - 文本字幕通过 onCues 回调至 Flutter 统一高清晰渲染，避免系统字体差异
 */
@OptIn(UnstableApi::class)
class DongwenExoPlayerView(
    private val context: Context,
    messenger: BinaryMessenger,
    private val viewId: Int
) : PlatformView, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private val activeViews = ConcurrentHashMap<Int, DongwenExoPlayerView>()
        fun find(viewId: Int): DongwenExoPlayerView? = activeViews[viewId]
    }

    private val rootContainer: FrameLayout = FrameLayout(context).apply {
        setBackgroundColor(Color.BLACK)
        isClickable = false
        isFocusable = false
        layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT
        )
    }

    private val aspectFrame: AspectRatioFrameLayout = AspectRatioFrameLayout(context).apply {
        resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
        isClickable = false
        isFocusable = false
        layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
            Gravity.CENTER
        )
    }

    private val surfaceView: SurfaceView = SurfaceView(context).apply {
        // 提升至 MediaOverlay 子层（-1），严格位于 FlutterView 底层暂停态 FlutterSurfaceView（-2）之上，
        // 同时仍严格位于窗口层（0：纯黑快门、PGS 图形字幕、Flutter HUD 控件与弹幕）及 HCPP Overlay（+1000）之下，
        // 彻底根治 Hybrid Composition / HCPP 下与 FlutterSurfaceView 同处 -2 层导致有声无画、透出上一页残影的问题。
        setZOrderMediaOverlay(true)
        isClickable = false
        isFocusable = false
        layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT
        )
    }

    // 首帧渲染前纯黑快门（对标 Media3 PlayerView exo_shutter），防止起播缓冲或切集瞬间露出未初始化表面
    private val shutterView: View = View(context).apply {
        setBackgroundColor(Color.BLACK)
        isClickable = false
        isFocusable = false
        layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT
        )
    }

    // 仅承载 PGS / VobSub / DVB 图形位图字幕（文本字幕继续统一走 Flutter 高清排版层，零重影）
    private val bitmapSubtitleView: SubtitleView = SubtitleView(context).apply {
        isClickable = false
        isFocusable = false
        setApplyEmbeddedStyles(true)
        setApplyEmbeddedFontSizes(true)
        layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT
        )
    }

    private val methodChannel = MethodChannel(messenger, "dongwen/exo_player_$viewId")
    private val eventChannel = EventChannel(messenger, "dongwen/exo_events_$viewId")
    private var eventSink: EventChannel.EventSink? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private var player: ExoPlayer? = null
    private var httpFactory: DefaultHttpDataSource.Factory = DefaultHttpDataSource.Factory()
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(15_000)
        .setReadTimeoutMs(20_000)
        .setUserAgent("Dongwen Player/${runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() ?: "2.2.16"} Media3")

    private var lastUrl: String? = null
    private var lastHeaders: Map<String, String> = emptyMap()
    private val externalSubs = mutableListOf<MediaItem.SubtitleConfiguration>()
    private var pendingExternalSubId: String? = null
    private var disposed = false

    private val pollRunnable = object : Runnable {
        override fun run() {
            if (disposed) return
            emitProgressSnapshot()
            mainHandler.postDelayed(this, 400L)
        }
    }

    init {
        activeViews[viewId] = this
        aspectFrame.addView(surfaceView)
        aspectFrame.addView(shutterView)
        aspectFrame.addView(bitmapSubtitleView)
        rootContainer.addView(aspectFrame)
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        initExoPlayer()
        mainHandler.postDelayed(pollRunnable, 400L)
    }

    /** 使用 PixelCopy 从 Media3 SurfaceView 安全抓取低分辨率帧供端侧 AI 弹幕防挡脸使用 */
    fun captureSurfaceFrame(
        width: Int,
        height: Int,
        copyHandler: Handler,
        onCaptured: (IntArray?, Int, Int) -> Unit
    ) {
        if (disposed || Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
            onCaptured(null, 0, 0)
            return
        }
        val surface = surfaceView.holder?.surface
        if (surface == null || !surface.isValid || surfaceView.width <= 0 || surfaceView.height <= 0) {
            onCaptured(null, 0, 0)
            return
        }
        val targetW = width.coerceIn(64, 320)
        val targetH = height.coerceIn(64, 320)
        val bitmap = try {
            Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888)
        } catch (_: Throwable) {
            onCaptured(null, 0, 0)
            return
        }
        try {
            PixelCopy.request(
                surfaceView,
                bitmap,
                { copyResult ->
                    if (copyResult == PixelCopy.SUCCESS && !disposed) {
                        val pixels = IntArray(targetW * targetH)
                        bitmap.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
                        bitmap.recycle()
                        onCaptured(pixels, targetW, targetH)
                    } else {
                        bitmap.recycle()
                        onCaptured(null, 0, 0)
                    }
                },
                copyHandler
            )
        } catch (_: Throwable) {
            bitmap.recycle()
            onCaptured(null, 0, 0)
        }
    }

    private fun initExoPlayer() {
        val renderersFactory = DefaultRenderersFactory(context)
            // EXTENSION_RENDERER_MODE_ON: 优先硬件视频解码 + 异步 MediaCodec 队列保证 60/120Hz 顺滑帧率
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)
            .setEnableDecoderFallback(true)
            .forceEnableMediaCodecAsynchronousQueueing()

        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                25_000, // minBufferMs
                90_000, // maxBufferMs（充足预读空间配合 8 路 4MB 满速代理）
                600,    // bufferForPlaybackMs（极速起播，首帧延迟立减 0.9s）
                1_200   // bufferForPlaybackAfterRebufferMs（拖拽后秒恢复播放）
            )
            .setBackBuffer(15_000, true)
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()

        val dataSourceFactory = DefaultDataSource.Factory(context, httpFactory)
        val mediaSourceFactory = DefaultMediaSourceFactory(context)
            .setDataSourceFactory(dataSourceFactory)

        val exo = ExoPlayer.Builder(context, renderersFactory)
            .setMediaSourceFactory(mediaSourceFactory)
            .setLoadControl(loadControl)
            .build()

        // 中间续播与拖拽直接吸附前序最近关键帧，零等待后续关键帧
        exo.setSeekParameters(SeekParameters.PREVIOUS_SYNC)
        exo.setVideoSurfaceView(surfaceView)
        exo.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                val activePlay = exo.playWhenReady &&
                    playbackState != Player.STATE_ENDED &&
                    playbackState != Player.STATE_IDLE
                surfaceView.keepScreenOn = activePlay
                emit(
                    mapOf(
                        "type" to "state",
                        "buffering" to (playbackState == Player.STATE_BUFFERING),
                        "ended" to (playbackState == Player.STATE_ENDED),
                        "playing" to activePlay
                    )
                )
                emitProgressSnapshot()
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                val activePlay = isPlaying ||
                    (exo.playWhenReady && exo.playbackState == Player.STATE_BUFFERING)
                surfaceView.keepScreenOn = activePlay
                emit(
                    mapOf(
                        "type" to "state",
                        "playing" to activePlay,
                        "buffering" to (exo.playbackState == Player.STATE_BUFFERING)
                    )
                )
            }

            override fun onRenderedFirstFrame() {
                mainHandler.post {
                    if (!disposed) {
                        shutterView.visibility = View.INVISIBLE
                    }
                }
            }

            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width > 0 && videoSize.height > 0) {
                    val ratio = (videoSize.width * videoSize.pixelWidthHeightRatio) /
                        videoSize.height.toFloat()
                    aspectFrame.setAspectRatio(ratio)
                    emit(
                        mapOf(
                            "type" to "videoSize",
                            "width" to videoSize.width,
                            "height" to videoSize.height,
                            "frameRate" to currentVideoFrameRate()
                        )
                    )
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                val targetExtId = pendingExternalSubId
                if (targetExtId != null) {
                    var foundGroup = -1
                    var foundTrack = -1
                    for (gi in 0 until tracks.groups.size) {
                        val g = tracks.groups[gi]
                        if (g.type != C.TRACK_TYPE_TEXT) continue
                        for (ti in 0 until g.length) {
                            val fid = g.getTrackFormat(ti).id
                            if (fid == targetExtId || (fid != null && fid.endsWith(targetExtId))) {
                                foundGroup = gi
                                foundTrack = ti
                                break
                            }
                        }
                        if (foundGroup >= 0) break
                    }
                    if (foundGroup >= 0) {
                        pendingExternalSubId = null
                        if (!tracks.groups[foundGroup].isTrackSelected(foundTrack)) {
                            selectTrack(exo, C.TRACK_TYPE_TEXT, foundGroup, foundTrack)
                        }
                    }
                }
                emitTracks(tracks)
            }

            override fun onCues(cueGroup: CueGroup) {
                val bitmapCues = cueGroup.cues.filter { it.bitmap != null }
                mainHandler.post {
                    if (!disposed) {
                        bitmapSubtitleView.setCues(bitmapCues)
                    }
                }
                val lines = cueGroup.cues
                    .filter { it.bitmap == null }
                    .mapNotNull { it.text?.toString()?.trim() }
                    .filter { it.isNotEmpty() }
                emit(
                    mapOf(
                        "type" to "subtitle",
                        "lines" to lines
                    )
                )
            }

            override fun onPlayerError(error: PlaybackException) {
                emit(
                    mapOf(
                        "type" to "error",
                        "code" to error.errorCodeName,
                        "message" to (error.localizedMessage ?: error.message ?: "ExoPlayer 播放异常")
                    )
                )
            }
        })
        player = exo
    }

    override fun getView(): View = rootContainer

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        player?.currentTracks?.let { emitTracks(it) }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val exo = player
        if (exo == null || disposed) {
            result.error("DISPOSED", "ExoPlayer already disposed", null)
            return
        }
        when (call.method) {
            "open" -> {
                val url = call.argument<String>("url") ?: ""
                @Suppress("UNCHECKED_CAST")
                val headers = (call.argument<Map<String, String>>("headers") ?: emptyMap())
                val startMs = (call.argument<Number>("startMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                val play = call.argument<Boolean>("play") ?: true

                lastUrl = url
                lastHeaders = headers
                externalSubs.clear()
                pendingExternalSubId = null
                shutterView.visibility = View.VISIBLE
                bitmapSubtitleView.setCues(emptyList())
                httpFactory.setDefaultRequestProperties(headers)

                val item = buildMediaItem(url)
                exo.setMediaItem(item, startMs)
                exo.prepare()
                exo.playWhenReady = play
                result.success(true)
            }
            "play" -> {
                exo.play()
                result.success(true)
            }
            "pause" -> {
                exo.pause()
                result.success(true)
            }
            "seek" -> {
                val ms = (call.argument<Number>("ms")?.toLong() ?: 0L).coerceAtLeast(0L)
                exo.seekTo(ms)
                result.success(true)
            }
            "setRate" -> {
                val rate = (call.argument<Number>("rate")?.toFloat() ?: 1.0f).coerceIn(0.25f, 4.0f)
                exo.playbackParameters = PlaybackParameters(rate)
                result.success(true)
            }
            "setVolume" -> {
                val vol = (call.argument<Number>("volume")?.toFloat() ?: 1.0f).coerceIn(0f, 1f)
                exo.volume = vol
                result.success(true)
            }
            "setFit" -> {
                val cover = call.argument<Boolean>("cover") ?: false
                aspectFrame.resizeMode = if (cover) {
                    AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                } else {
                    AspectRatioFrameLayout.RESIZE_MODE_FIT
                }
                result.success(true)
            }
            "selectAudioTrack" -> {
                val groupIdx = call.argument<Int>("groupIndex") ?: -1
                val trackIdx = call.argument<Int>("trackIndex") ?: 0
                selectTrack(exo, C.TRACK_TYPE_AUDIO, groupIdx, trackIdx)
                result.success(true)
            }
            "selectSubtitleTrack" -> {
                val groupIdx = call.argument<Int>("groupIndex") ?: -1
                val trackIdx = call.argument<Int>("trackIndex") ?: 0
                if (groupIdx < 0) {
                    pendingExternalSubId = null
                    bitmapSubtitleView.setCues(emptyList())
                    exo.trackSelectionParameters = exo.trackSelectionParameters
                        .buildUpon()
                        .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
                        .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                        .build()
                    emit(mapOf("type" to "subtitle", "lines" to emptyList<String>()))
                } else {
                    pendingExternalSubId = null
                    bitmapSubtitleView.setCues(emptyList())
                    selectTrack(exo, C.TRACK_TYPE_TEXT, groupIdx, trackIdx)
                }
                result.success(true)
            }
            "loadExternalSubtitle" -> {
                val subUrl = call.argument<String>("url") ?: ""
                val label = call.argument<String>("label") ?: "外挂字幕"
                val lang = call.argument<String>("language") ?: "zh"
                val curUrl = lastUrl
                if (subUrl.isNotEmpty() && !curUrl.isNullOrEmpty()) {
                    if (subUrl.startsWith("/")) {
                        val f = java.io.File(subUrl)
                        if (!f.exists() || f.length() < 8L) {
                            result.success(false)
                            return
                        }
                    }
                    val mime = guessSubtitleMime(subUrl)
                    val parsedUri = if (subUrl.startsWith("/")) {
                        Uri.fromFile(java.io.File(subUrl))
                    } else {
                        Uri.parse(subUrl)
                    }
                    val extId = "dongwen_ext_sub"
                    val cfg = MediaItem.SubtitleConfiguration.Builder(parsedUri)
                        .setId(extId)
                        .setMimeType(mime)
                        .setLanguage(lang.ifEmpty { "zh" })
                        .setLabel(label)
                        .setSelectionFlags(C.SELECTION_FLAG_DEFAULT or C.SELECTION_FLAG_FORCED)
                        .build()
                    externalSubs.clear()
                    externalSubs.add(cfg)
                    pendingExternalSubId = extId
                    bitmapSubtitleView.setCues(emptyList())
                    val pos = exo.currentPosition.coerceAtLeast(0L)
                    val wasPlaying = exo.playWhenReady
                    exo.trackSelectionParameters = exo.trackSelectionParameters
                        .buildUpon()
                        .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                        .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                        .setPreferredTextLanguage(lang.ifEmpty { "zh" })
                        .build()
                    exo.setMediaItem(buildMediaItem(curUrl), pos)
                    exo.prepare()
                    exo.playWhenReady = wasPlaying
                }
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun buildMediaItem(url: String): MediaItem {
        val parsedUri = if (url.startsWith("/")) {
            Uri.fromFile(java.io.File(url))
        } else {
            Uri.parse(url)
        }
        val builder = MediaItem.Builder().setUri(parsedUri)
        if (externalSubs.isNotEmpty()) {
            builder.setSubtitleConfigurations(externalSubs.toList())
        }
        return builder.build()
    }

    private fun guessSubtitleMime(url: String): String {
        val lower = url.lowercase().substringBefore('?')
        return when {
            lower.endsWith(".vtt") -> MimeTypes.TEXT_VTT
            lower.endsWith(".ass") || lower.endsWith(".ssa") -> MimeTypes.TEXT_SSA
            else -> MimeTypes.APPLICATION_SUBRIP
        }
    }

    private fun selectTrack(exo: ExoPlayer, trackType: Int, groupIdx: Int, trackIdx: Int) {
        val groups = exo.currentTracks.groups
        if (groupIdx < 0 || groupIdx >= groups.size) return
        val g = groups[groupIdx]
        if (g.type != trackType) return
        val params = exo.trackSelectionParameters
            .buildUpon()
            .setTrackTypeDisabled(trackType, false)
            .clearOverridesOfType(trackType)
            .addOverride(TrackSelectionOverride(g.mediaTrackGroup, trackIdx))
            .build()
        exo.trackSelectionParameters = params
    }

    /** 当前视频轨帧率（Media3 Format.frameRate），未知时返回 -1 */
    private fun currentVideoFrameRate(): Float {
        val exo = player ?: return -1f
        val direct = exo.videoFormat?.frameRate ?: -1f
        if (direct > 0f) return direct
        for (g in exo.currentTracks.groups) {
            if (g.type != C.TRACK_TYPE_VIDEO) continue
            for (ti in 0 until g.length) {
                val fr = g.getTrackFormat(ti).frameRate
                if (fr > 0f && (g.isTrackSelected(ti) || g.length == 1)) return fr
            }
        }
        return -1f
    }

    private fun emitTracks(tracks: Tracks) {
        val audios = mutableListOf<Map<String, Any?>>()
        val subs = mutableListOf<Map<String, Any?>>()
        var videoMime = ""
        var videoCodec = ""
        var videoColorTransfer = C.INDEX_UNSET
        var activeAudioId = ""
        var activeSubId = "no"

        for (gi in 0 until tracks.groups.size) {
            val g = tracks.groups[gi]
            for (ti in 0 until g.length) {
                val fmt = g.getTrackFormat(ti)
                val selected = g.isTrackSelected(ti)
                when (g.type) {
                    C.TRACK_TYPE_VIDEO -> {
                        if (selected || videoMime.isEmpty()) {
                            videoMime = fmt.sampleMimeType ?: ""
                            videoCodec = fmt.codecs ?: ""
                            videoColorTransfer = fmt.colorInfo?.colorTransfer ?: C.INDEX_UNSET
                        }
                    }
                    C.TRACK_TYPE_AUDIO -> {
                        val id = "$gi:$ti"
                        if (selected) activeAudioId = id
                        audios.add(
                            mapOf(
                                "id" to id,
                                "groupIndex" to gi,
                                "trackIndex" to ti,
                                "title" to (fmt.label ?: ""),
                                "language" to (fmt.language ?: ""),
                                "codec" to (fmt.sampleMimeType?.substringAfter('/') ?: ""),
                                "channels" to fmt.channelCount,
                                "selected" to selected
                            )
                        )
                    }
                    C.TRACK_TYPE_TEXT -> {
                        val id = "$gi:$ti"
                        if (selected) activeSubId = id
                        subs.add(
                            mapOf(
                                "id" to id,
                                "groupIndex" to gi,
                                "trackIndex" to ti,
                                "title" to (fmt.label ?: ""),
                                "language" to (fmt.language ?: ""),
                                "codec" to (fmt.sampleMimeType?.substringAfter('/') ?: ""),
                                "selected" to selected
                            )
                        )
                    }
                }
            }
        }

        val isDolbyVision = videoMime.equals(MimeTypes.VIDEO_DOLBY_VISION, ignoreCase = true) ||
            videoCodec.startsWith("dvh", ignoreCase = true) ||
            videoCodec.startsWith("dvhe", ignoreCase = true) ||
            videoCodec.startsWith("dav1", ignoreCase = true)
        val isPq = videoColorTransfer == C.COLOR_TRANSFER_ST2084
        val isHlg = videoColorTransfer == C.COLOR_TRANSFER_HLG
        val isHdr = isDolbyVision || isPq || isHlg
        val colorLabel = when {
            isDolbyVision -> "Dolby Vision"
            isPq -> "HDR10 (PQ)"
            isHlg -> "HLG"
            videoColorTransfer == C.COLOR_TRANSFER_SDR -> "SDR (BT.709)"
            else -> ""
        }

        emit(
            mapOf(
                "type" to "tracks",
                "audio" to audios,
                "subtitle" to subs,
                "activeAudioId" to activeAudioId,
                "activeSubtitleId" to activeSubId,
                "videoMime" to videoMime,
                "videoCodec" to videoCodec,
                "isHdr" to isHdr,
                "colorLabel" to colorLabel,
                "frameRate" to currentVideoFrameRate()
            )
        )
    }

    private fun emitProgressSnapshot() {
        val exo = player ?: return
        val dur = exo.duration
        val pos = exo.currentPosition.coerceAtLeast(0L)
        val buf = exo.bufferedPosition.coerceAtLeast(0L)
        val activePlay = exo.playWhenReady &&
            exo.playbackState != Player.STATE_ENDED &&
            exo.playbackState != Player.STATE_IDLE
        emit(
            mapOf(
                "type" to "progress",
                "positionMs" to pos,
                "durationMs" to if (dur == C.TIME_UNSET || dur < 0) 0L else dur,
                "bufferedMs" to buf,
                "playing" to activePlay,
                "buffering" to (exo.playbackState == Player.STATE_BUFFERING)
            )
        )
    }

    private fun emit(payload: Map<String, Any?>) {
        if (disposed) return
        mainHandler.post {
            try {
                eventSink?.success(payload)
            } catch (_: Throwable) {
            }
        }
    }

    override fun dispose() {
        if (disposed) return
        disposed = true
        activeViews.remove(viewId, this)
        mainHandler.removeCallbacks(pollRunnable)
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
        try {
            surfaceView.keepScreenOn = false
            bitmapSubtitleView.setCues(emptyList())
            player?.clearVideoSurfaceView(surfaceView)
            player?.release()
        } catch (_: Throwable) {
        }
        player = null
    }
}
