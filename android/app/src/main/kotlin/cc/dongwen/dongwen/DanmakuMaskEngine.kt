package cc.dongwen.dongwen

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import org.tensorflow.lite.Interpreter
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 端侧离线 AI 弹幕防挡脸引擎（LiteRT 1.4.2 + MobileNetV2 DeepLabV3）：
 * - 零 GMS 依赖、全 16KB 页对齐，完全运行在单线程后台工作队列，绝不阻塞视频解码与 120Hz UI
 * - 采用保持原始长宽比的 Letterbox 缩放（避免 16:9 影视画面压扁影响多人/远景人脸检出）
 * - 支持全黑帧快速检测（供 Dart 侧发现黑屏抓帧后秒切 Window PixelCopy），并返回实时诊断信息
 * - 输出紧凑 128×72 膨胀羽化 Alpha 遮罩 + 时序 EMA 平滑，确保暗场电影与 3D 动漫人物也能清晰挡住弹幕
 */
class DanmakuMaskEngine(private val appContext: Context) {

    companion object {
        private const val MODEL_ASSET = "models/deeplab_v3.tflite"
        private const val INPUT_SIZE = 257
        private const val NUM_CLASSES = 21
        private const val PERSON_CLASS = 15
        private const val MASK_W = 128
        private const val MASK_H = 72
        private const val INV_127_5 = 1.0f / 127.5f
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "dongwen-danmaku-ai").apply {
            isDaemon = true
            priority = Thread.NORM_PRIORITY - 1
        }
    }
    private val closed = AtomicBoolean(false)

    // 以下字段仅在单线程 executor 内读写，零锁竞争
    private var interpreter: Interpreter? = null
    // 必须强引用模型 DirectByteBuffer 直至 interpreter.close() 之后，防止 ART GC 回收导致底层 FlatBuffer 指针悬空闪退
    private var modelBuffer: ByteBuffer? = null
    private var initAttempted = false
    @Volatile
    var lastInitError: String? = null
        private set
    private var inputBuffer: ByteBuffer? = null
    private var inputFloats: FloatBuffer? = null
    private var outputBuffer: ByteBuffer? = null
    private var outputFloats: FloatBuffer? = null
    private val rawMask = FloatArray(MASK_W * MASK_H)
    private val dilateMask = FloatArray(MASK_W * MASK_H)
    private val blurMask = FloatArray(MASK_W * MASK_H)
    private val emaMask = FloatArray(MASK_W * MASK_H)
    private val outAlpha = ByteArray(MASK_W * MASK_H)
    private var hasEma = false

    fun hasModelAsset(): Boolean {
        return try {
            appContext.assets.open(MODEL_ASSET).use { true }
        } catch (_: Throwable) {
            false
        }
    }

    fun segmentRgbaAsync(
        rgba: ByteArray,
        width: Int,
        height: Int,
        rowStride: Int = width * 4,
        onDone: (Map<String, Any?>) -> Unit
    ) {
        val effStride = if (rowStride >= width * 4) rowStride else width * 4
        if (closed.get() || executor.isShutdown || width <= 0 || height <= 0 || rgba.size < effStride * height) {
            postResult(mapOf("hasPerson" to false, "error" to "invalid_rgba_buffer"), onDone)
            return
        }
        try {
            executor.execute {
                val res = try {
                    runInferenceFromRgba(rgba, width, height, effStride)
                } catch (e: Throwable) {
                    mapOf(
                        "hasPerson" to false,
                        "error" to "${e.javaClass.simpleName}: ${e.message ?: "inference_failed"}"
                    )
                }
                postResult(res, onDone)
            }
        } catch (_: Throwable) {
            postResult(mapOf("hasPerson" to false, "error" to "executor_closed"), onDone)
        }
    }

    fun segmentArgbPixelsAsync(
        argb: IntArray,
        width: Int,
        height: Int,
        onDone: (Map<String, Any?>) -> Unit
    ) {
        if (closed.get() || executor.isShutdown || width <= 0 || height <= 0 || argb.size < width * height) {
            postResult(mapOf("hasPerson" to false, "error" to "invalid_argb_buffer"), onDone)
            return
        }
        try {
            executor.execute {
                val res = try {
                    runInferenceFromArgb(argb, width, height)
                } catch (e: Throwable) {
                    mapOf(
                        "hasPerson" to false,
                        "error" to "${e.javaClass.simpleName}: ${e.message ?: "inference_failed"}"
                    )
                }
                postResult(res, onDone)
            }
        } catch (_: Throwable) {
            postResult(mapOf("hasPerson" to false, "error" to "executor_closed"), onDone)
        }
    }

    fun resetTemporalState() {
        if (closed.get() || executor.isShutdown) return
        runCatching {
            executor.execute {
                hasEma = false
                emaMask.fill(0f)
            }
        }
    }

    fun releaseModelOnly() {
        if (closed.get() || executor.isShutdown) return
        runCatching {
            executor.execute {
                hasEma = false
                emaMask.fill(0f)
                runCatching { interpreter?.close() }
                interpreter = null
                modelBuffer = null
                initAttempted = false
                lastInitError = null
                inputBuffer = null
                inputFloats = null
                outputBuffer = null
                outputFloats = null
            }
        }
    }

    fun close() {
        if (!closed.compareAndSet(false, true)) return
        runCatching {
            executor.execute {
                runCatching { interpreter?.close() }
                interpreter = null
                modelBuffer = null
                inputBuffer = null
                inputFloats = null
                outputBuffer = null
                outputFloats = null
            }
        }
        executor.shutdown()
    }

    private fun postResult(payload: Map<String, Any?>, onDone: (Map<String, Any?>) -> Unit) {
        mainHandler.post { onDone(payload) }
    }

    private fun ensureInterpreter(): Interpreter? {
        interpreter?.let { return it }
        if (initAttempted || closed.get()) return null
        initAttempted = true
        lastInitError = null

        val modelBuf = try {
            loadModelBuffer()
        } catch (e: Throwable) {
            lastInitError = "model_load: ${e.javaClass.simpleName}: ${e.message}"
            return null
        }

        val interp = try {
            val opts = Interpreter.Options().apply {
                setNumThreads(2)
                setUseXNNPACK(true)
            }
            Interpreter(modelBuf, opts)
        } catch (firstErr: Throwable) {
            // 部分特殊 SOC 若 XNNPACK delegate 初始化失败，自动回退纯 CPU 推理
            try {
                val fallbackOpts = Interpreter.Options().apply {
                    setNumThreads(2)
                    setUseXNNPACK(false)
                }
                Interpreter(modelBuf, fallbackOpts)
            } catch (secondErr: Throwable) {
                lastInitError =
                    "interp_init: ${firstErr.javaClass.simpleName}: ${firstErr.message} / ${secondErr.message}"
                return null
            }
        }

        return try {
            val expectedInBytes = INPUT_SIZE * INPUT_SIZE * 3 * 4
            val expectedOutBytes = INPUT_SIZE * INPUT_SIZE * NUM_CLASSES * 4
            val actualInBytes = interp.getInputTensor(0).numBytes()
            val actualOutBytes = interp.getOutputTensor(0).numBytes()
            if (actualInBytes != expectedInBytes || actualOutBytes != expectedOutBytes) {
                runCatching { interp.close() }
                lastInitError = "tensor_mismatch: in=$actualInBytes out=$actualOutBytes"
                return null
            }
            val inBuf = ByteBuffer.allocateDirect(expectedInBytes)
                .order(ByteOrder.nativeOrder())
            val outBuf = ByteBuffer.allocateDirect(expectedOutBytes)
                .order(ByteOrder.nativeOrder())
            modelBuffer = modelBuf
            inputBuffer = inBuf
            inputFloats = inBuf.asFloatBuffer()
            outputBuffer = outBuf
            outputFloats = outBuf.asFloatBuffer()
            interpreter = interp
            interp
        } catch (e: Throwable) {
            runCatching { interp.close() }
            modelBuffer = null
            lastInitError = "buffer_alloc: ${e.javaClass.simpleName}: ${e.message}"
            null
        }
    }

    private fun loadModelBuffer(): ByteBuffer {
        // 统一拷入自有 DirectByteBuffer（仅 2.65MB），由 modelBuffer 字段强引用托管生命周期，
        // 避免 Android 15/16 16KB 页设备上 APK mmap 偏移对齐或 Cleaner 提前 munmap 引发 native 闪退
        val bytes = appContext.assets.open(MODEL_ASSET).use { it.readBytes() }
        val direct = ByteBuffer.allocateDirect(bytes.size).order(ByteOrder.nativeOrder())
        direct.put(bytes)
        direct.rewind()
        return direct
    }

    private data class Letterbox(val padX: Int, val padY: Int, val boxW: Int, val boxH: Int)

    private fun computeLetterbox(srcW: Int, srcH: Int): Letterbox {
        val scale = min(INPUT_SIZE.toFloat() / srcW.toFloat(), INPUT_SIZE.toFloat() / srcH.toFloat())
        val boxW = (srcW * scale).roundToInt().coerceIn(1, INPUT_SIZE)
        val boxH = (srcH * scale).roundToInt().coerceIn(1, INPUT_SIZE)
        val padX = (INPUT_SIZE - boxW) / 2
        val padY = (INPUT_SIZE - boxH) / 2
        return Letterbox(padX, padY, boxW, boxH)
    }

    private fun isRgbaFrameBlack(rgba: ByteArray, srcW: Int, srcH: Int, rowStride: Int): Boolean {
        val stepX = max(1, srcW / 8)
        val stepY = max(1, srcH / 8)
        var maxChannel = 0
        var y = stepY / 2
        while (y < srcH) {
            val rowOff = y * rowStride
            var x = stepX / 2
            while (x < srcW) {
                val p = rowOff + x * 4
                val r = rgba[p].toInt() and 0xFF
                val g = rgba[p + 1].toInt() and 0xFF
                val b = rgba[p + 2].toInt() and 0xFF
                val m = max(r, max(g, b))
                if (m > maxChannel) maxChannel = m
                if (maxChannel >= 8) return false
                x += stepX
            }
            y += stepY
        }
        return true
    }

    private fun isArgbFrameBlack(argb: IntArray, srcW: Int, srcH: Int): Boolean {
        val stepX = max(1, srcW / 8)
        val stepY = max(1, srcH / 8)
        var maxChannel = 0
        var y = stepY / 2
        while (y < srcH) {
            val rowOff = y * srcW
            var x = stepX / 2
            while (x < srcW) {
                val px = argb[rowOff + x]
                val r = (px ushr 16) and 0xFF
                val g = (px ushr 8) and 0xFF
                val b = px and 0xFF
                val m = max(r, max(g, b))
                if (m > maxChannel) maxChannel = m
                if (maxChannel >= 8) return false
                x += stepX
            }
            y += stepY
        }
        return true
    }

    private fun runInferenceFromRgba(
        rgba: ByteArray,
        srcW: Int,
        srcH: Int,
        rowStride: Int
    ): Map<String, Any?> {
        if (isRgbaFrameBlack(rgba, srcW, srcH, rowStride)) {
            return mapOf(
                "width" to MASK_W,
                "height" to MASK_H,
                "hasPerson" to false,
                "frameBlack" to true
            )
        }
        val interp = ensureInterpreter()
            ?: return mapOf(
                "hasPerson" to false,
                "error" to (lastInitError ?: "interpreter_unavailable")
            )
        val inBuf = inputBuffer ?: return mapOf("hasPerson" to false, "error" to "no_input_buffer")
        val inFl = inputFloats ?: return mapOf("hasPerson" to false, "error" to "no_input_floats")
        val outBuf = outputBuffer ?: return mapOf("hasPerson" to false, "error" to "no_output_buffer")
        val outFl = outputFloats ?: return mapOf("hasPerson" to false, "error" to "no_output_floats")

        val t0 = SystemClock.elapsedRealtime()
        val lb = computeLetterbox(srcW, srcH)
        clearInputToZero(inFl)
        for (dy in 0 until lb.boxH) {
            val sy = (dy * srcH) / lb.boxH
            val srcRow = sy * rowStride
            val dstRow = (lb.padY + dy) * INPUT_SIZE + lb.padX
            for (dx in 0 until lb.boxW) {
                val sx = (dx * srcW) / lb.boxW
                val sp = srcRow + sx * 4
                val dp = (dstRow + dx) * 3
                val r = rgba[sp].toInt() and 0xFF
                val g = rgba[sp + 1].toInt() and 0xFF
                val b = rgba[sp + 2].toInt() and 0xFF
                inFl.put(dp, (r - 127.5f) * INV_127_5)
                inFl.put(dp + 1, (g - 127.5f) * INV_127_5)
                inFl.put(dp + 2, (b - 127.5f) * INV_127_5)
            }
        }

        inBuf.rewind()
        outBuf.rewind()
        interp.run(inBuf, outBuf)
        val elapsedMs = (SystemClock.elapsedRealtime() - t0).toInt()
        return postProcessMask(outFl, lb, elapsedMs)
    }

    private fun runInferenceFromArgb(argb: IntArray, srcW: Int, srcH: Int): Map<String, Any?> {
        if (isArgbFrameBlack(argb, srcW, srcH)) {
            return mapOf(
                "width" to MASK_W,
                "height" to MASK_H,
                "hasPerson" to false,
                "frameBlack" to true
            )
        }
        val interp = ensureInterpreter()
            ?: return mapOf(
                "hasPerson" to false,
                "error" to (lastInitError ?: "interpreter_unavailable")
            )
        val inBuf = inputBuffer ?: return mapOf("hasPerson" to false, "error" to "no_input_buffer")
        val inFl = inputFloats ?: return mapOf("hasPerson" to false, "error" to "no_input_floats")
        val outBuf = outputBuffer ?: return mapOf("hasPerson" to false, "error" to "no_output_buffer")
        val outFl = outputFloats ?: return mapOf("hasPerson" to false, "error" to "no_output_floats")

        val t0 = SystemClock.elapsedRealtime()
        val lb = computeLetterbox(srcW, srcH)
        clearInputToZero(inFl)
        for (dy in 0 until lb.boxH) {
            val sy = (dy * srcH) / lb.boxH
            val srcRow = sy * srcW
            val dstRow = (lb.padY + dy) * INPUT_SIZE + lb.padX
            for (dx in 0 until lb.boxW) {
                val sx = (dx * srcW) / lb.boxW
                val px = argb[srcRow + sx]
                val dp = (dstRow + dx) * 3
                val r = (px ushr 16) and 0xFF
                val g = (px ushr 8) and 0xFF
                val b = px and 0xFF
                inFl.put(dp, (r - 127.5f) * INV_127_5)
                inFl.put(dp + 1, (g - 127.5f) * INV_127_5)
                inFl.put(dp + 2, (b - 127.5f) * INV_127_5)
            }
        }

        inBuf.rewind()
        outBuf.rewind()
        interp.run(inBuf, outBuf)
        val elapsedMs = (SystemClock.elapsedRealtime() - t0).toInt()
        return postProcessMask(outFl, lb, elapsedMs)
    }

    private fun clearInputToZero(inFl: FloatBuffer) {
        val total = INPUT_SIZE * INPUT_SIZE * 3
        for (i in 0 until total) {
            inFl.put(i, 0f)
        }
    }

    private fun postProcessMask(
        outFl: FloatBuffer,
        lb: Letterbox,
        inferenceMs: Int
    ): Map<String, Any?> {
        val boxWf = lb.boxW.toFloat()
        val boxHf = lb.boxH.toFloat()
        val invMaskW = 1.0f / MASK_W.toFloat()
        val invMaskH = 1.0f / MASK_H.toFloat()

        // 1. 仅从有效视频画幅区域提取 person (class 15) 概率；采用更适合影视暗场与 3D 动漫的灵敏阈值 [0.14..0.44]
        for (my in 0 until MASK_H) {
            val oy = lb.padY + (((my + 0.5f) * invMaskH) * boxHf).toInt().coerceIn(0, lb.boxH - 1)
            val rowOff = my * MASK_W
            for (mx in 0 until MASK_W) {
                val ox = lb.padX + (((mx + 0.5f) * invMaskW) * boxWf).toInt().coerceIn(0, lb.boxW - 1)
                val base = (oy * INPUT_SIZE + ox) * NUM_CLASSES
                var maxLogit = outFl.get(base)
                for (c in 1 until NUM_CLASSES) {
                    val v = outFl.get(base + c)
                    if (v > maxLogit) maxLogit = v
                }
                val personLogit = outFl.get(base + PERSON_CLASS)
                val prob = if (personLogit < maxLogit - 5.5f) {
                    0f
                } else {
                    var sumExp = 0.0
                    for (c in 0 until NUM_CLASSES) {
                        val diff = (outFl.get(base + c) - maxLogit).toDouble()
                        if (diff > -12.0) {
                            sumExp += exp(diff)
                        }
                    }
                    if (sumExp > 0.0) {
                        (exp((personLogit - maxLogit).toDouble()) / sumExp).toFloat()
                    } else {
                        0f
                    }
                }
                rawMask[rowOff + mx] = ((prob - 0.14f) / 0.30f).coerceIn(0f, 1f)
            }
        }

        // 2. 第一遍 3×3 膨胀偏置滤镜（在人脸/发丝外缘留出约 4-6dp 保护带，防止弹幕擦边压眼）
        for (y in 0 until MASK_H) {
            val y0 = max(0, y - 1)
            val y1 = min(MASK_H - 1, y + 1)
            val rowOff = y * MASK_W
            for (x in 0 until MASK_W) {
                val x0 = max(0, x - 1)
                val x1 = min(MASK_W - 1, x + 1)
                var sum = 0f
                var mxVal = 0f
                var cnt = 0
                for (ny in y0..y1) {
                    val nRow = ny * MASK_W
                    for (nx in x0..x1) {
                        val v = rawMask[nRow + nx]
                        sum += v
                        if (v > mxVal) mxVal = v
                        cnt++
                    }
                }
                dilateMask[rowOff + x] = (mxVal * 0.72f + (sum / cnt) * 0.28f).coerceIn(0f, 1f)
            }
        }

        // 3. 第二遍轻量 3×3 柔化羽化，消除方块边缘
        for (y in 0 until MASK_H) {
            val y0 = max(0, y - 1)
            val y1 = min(MASK_H - 1, y + 1)
            val rowOff = y * MASK_W
            for (x in 0 until MASK_W) {
                val x0 = max(0, x - 1)
                val x1 = min(MASK_W - 1, x + 1)
                var sum = 0f
                var cnt = 0
                for (ny in y0..y1) {
                    val nRow = ny * MASK_W
                    for (nx in x0..x1) {
                        sum += dilateMask[nRow + nx]
                        cnt++
                    }
                }
                blurMask[rowOff + x] = (sum / cnt).coerceIn(0f, 1f)
            }
        }

        // 4. 时序 EMA 平滑（抑制帧间闪烁）并统计人物像素占比
        var activePixels = 0
        val total = MASK_W * MASK_H
        for (i in 0 until total) {
            val cur = blurMask[i]
            val smooth = if (hasEma) {
                cur * 0.62f + emaMask[i] * 0.38f
            } else {
                cur
            }
            emaMask[i] = smooth
            if (smooth > 0.14f) activePixels++
            outAlpha[i] = (smooth * 255f).roundToInt().coerceIn(0, 255).toByte()
        }
        hasEma = true

        if (activePixels < 16) {
            return mapOf(
                "width" to MASK_W,
                "height" to MASK_H,
                "hasPerson" to false,
                "frameBlack" to false,
                "inferenceMs" to inferenceMs
            )
        }
        return mapOf(
            "width" to MASK_W,
            "height" to MASK_H,
            "hasPerson" to true,
            "frameBlack" to false,
            "inferenceMs" to inferenceMs,
            "coveragePct" to ((activePixels * 100) / total),
            "alpha" to outAlpha.copyOf()
        )
    }
}
