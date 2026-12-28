package cc.dongwen.dongwen

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.tensorflow.lite.Interpreter
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel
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
 * - 输出紧凑 128×72 柔和羽化 Alpha 遮罩 + 轻度时序 EMA 平滑，兼顾边缘丝滑度与低功耗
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
    private var initAttempted = false
    private var inputBuffer: ByteBuffer? = null
    private var inputFloats: FloatBuffer? = null
    private var outputBuffer: ByteBuffer? = null
    private var outputFloats: FloatBuffer? = null
    private val rawMask = FloatArray(MASK_W * MASK_H)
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
        onDone: (Map<String, Any>?) -> Unit
    ) {
        if (closed.get() || width <= 0 || height <= 0 || rgba.size < width * height * 4) {
            postResult(null, onDone)
            return
        }
        executor.execute {
            val res = runCatching {
                runInferenceFromRgba(rgba, width, height)
            }.getOrNull()
            postResult(res, onDone)
        }
    }

    fun segmentArgbPixelsAsync(
        argb: IntArray,
        width: Int,
        height: Int,
        onDone: (Map<String, Any>?) -> Unit
    ) {
        if (closed.get() || width <= 0 || height <= 0 || argb.size < width * height) {
            postResult(null, onDone)
            return
        }
        executor.execute {
            val res = runCatching {
                runInferenceFromArgb(argb, width, height)
            }.getOrNull()
            postResult(res, onDone)
        }
    }

    fun resetTemporalState() {
        if (closed.get()) return
        executor.execute {
            hasEma = false
            emaMask.fill(0f)
        }
    }

    fun releaseModelOnly() {
        if (closed.get()) return
        executor.execute {
            hasEma = false
            emaMask.fill(0f)
            runCatching { interpreter?.close() }
            interpreter = null
            initAttempted = false
            inputBuffer = null
            inputFloats = null
            outputBuffer = null
            outputFloats = null
        }
    }

    fun close() {
        if (!closed.compareAndSet(false, true)) return
        executor.execute {
            runCatching { interpreter?.close() }
            interpreter = null
            inputBuffer = null
            inputFloats = null
            outputBuffer = null
            outputFloats = null
        }
        executor.shutdown()
    }

    private fun postResult(payload: Map<String, Any>?, onDone: (Map<String, Any>?) -> Unit) {
        mainHandler.post { onDone(payload) }
    }

    private fun ensureInterpreter(): Interpreter? {
        interpreter?.let { return it }
        if (initAttempted || closed.get()) return null
        initAttempted = true
        return try {
            val modelBuf = loadModelBuffer()
            val opts = Interpreter.Options().apply {
                setNumThreads(2)
                setUseXNNPACK(true)
            }
            val interp = Interpreter(modelBuf, opts)
            val inBuf = ByteBuffer.allocateDirect(INPUT_SIZE * INPUT_SIZE * 3 * 4)
                .order(ByteOrder.nativeOrder())
            val outBuf = ByteBuffer.allocateDirect(INPUT_SIZE * INPUT_SIZE * NUM_CLASSES * 4)
                .order(ByteOrder.nativeOrder())
            inputBuffer = inBuf
            inputFloats = inBuf.asFloatBuffer()
            outputBuffer = outBuf
            outputFloats = outBuf.asFloatBuffer()
            interpreter = interp
            interp
        } catch (_: Throwable) {
            null
        }
    }

    private fun loadModelBuffer(): ByteBuffer {
        try {
            appContext.assets.openFd(MODEL_ASSET).use { afd ->
                FileInputStream(afd.fileDescriptor).use { fis ->
                    val mapped: MappedByteBuffer = fis.channel.map(
                        FileChannel.MapMode.READ_ONLY,
                        afd.startOffset,
                        afd.declaredLength
                    )
                    return mapped
                }
            }
        } catch (_: Throwable) {
            val bytes = appContext.assets.open(MODEL_ASSET).use { it.readBytes() }
            val direct = ByteBuffer.allocateDirect(bytes.size).order(ByteOrder.nativeOrder())
            direct.put(bytes)
            direct.rewind()
            return direct
        }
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

    private fun runInferenceFromRgba(rgba: ByteArray, srcW: Int, srcH: Int): Map<String, Any>? {
        val interp = ensureInterpreter() ?: return null
        val inBuf = inputBuffer ?: return null
        val inFl = inputFloats ?: return null
        val outBuf = outputBuffer ?: return null
        val outFl = outputFloats ?: return null

        val lb = computeLetterbox(srcW, srcH)
        clearInputToZero(inFl)
        for (dy in 0 until lb.boxH) {
            val sy = (dy * srcH) / lb.boxH
            val srcRow = sy * srcW
            val dstRow = (lb.padY + dy) * INPUT_SIZE + lb.padX
            for (dx in 0 until lb.boxW) {
                val sx = (dx * srcW) / lb.boxW
                val sp = (srcRow + sx) * 4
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
        return postProcessMask(outFl, lb)
    }

    private fun runInferenceFromArgb(argb: IntArray, srcW: Int, srcH: Int): Map<String, Any>? {
        val interp = ensureInterpreter() ?: return null
        val inBuf = inputBuffer ?: return null
        val inFl = inputFloats ?: return null
        val outBuf = outputBuffer ?: return null
        val outFl = outputFloats ?: return null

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
        return postProcessMask(outFl, lb)
    }

    private fun clearInputToZero(inFl: FloatBuffer) {
        val total = INPUT_SIZE * INPUT_SIZE * 3
        for (i in 0 until total) {
            inFl.put(i, 0f)
        }
    }

    private fun postProcessMask(outFl: FloatBuffer, lb: Letterbox): Map<String, Any> {
        val boxWf = lb.boxW.toFloat()
        val boxHf = lb.boxH.toFloat()
        val invMaskW = 1.0f / MASK_W.toFloat()
        val invMaskH = 1.0f / MASK_H.toFloat()

        // 1. 仅从有效视频画幅区域提取 person (class 15) 概率并做柔和阈值映射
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
                // 柔和边缘过渡 [0.24 .. 0.64] -> [0 .. 1]
                rawMask[rowOff + mx] = ((prob - 0.24f) * 2.5f).coerceIn(0f, 1f)
            }
        }

        // 2. 轻量 3×3 微膨胀羽化，让弹幕提前 1–2px 柔滑隐入发丝与人脸轮廓背后，杜绝锯齿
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
                val avg = sum / cnt
                blurMask[rowOff + x] = (mxVal * 0.52f + avg * 0.48f).coerceIn(0f, 1f)
            }
        }

        // 3. 轻度时序 EMA 平滑（抑制帧间闪烁）并统计有效人物像素
        var activePixels = 0
        val total = MASK_W * MASK_H
        for (i in 0 until total) {
            val cur = blurMask[i]
            val smooth = if (hasEma) {
                cur * 0.58f + emaMask[i] * 0.42f
            } else {
                cur
            }
            emaMask[i] = smooth
            if (smooth > 0.12f) activePixels++
            outAlpha[i] = (smooth * 255f).roundToInt().coerceIn(0, 255).toByte()
        }
        hasEma = true

        if (activePixels < 18) {
            return mapOf(
                "width" to MASK_W,
                "height" to MASK_H,
                "hasPerson" to false
            )
        }
        return mapOf(
            "width" to MASK_W,
            "height" to MASK_H,
            "hasPerson" to true,
            "alpha" to outAlpha.copyOf()
        )
    }
}
