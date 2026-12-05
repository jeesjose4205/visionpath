package com.example.visionpath

import android.content.res.AssetManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.tensorflow.lite.Interpreter
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel

/** One serialized worker for camera inference. Map weights directly from the APK. */
class ClothingClassifier(private val assets: AssetManager, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "visionpath/clothing",
        StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
    private val models = mutableMapOf<String, Interpreter>()
    private val buffers = mutableMapOf<String, ByteBuffer>()
    private val watchdog = java.util.concurrent.Executors.newSingleThreadScheduledExecutor()
    private var closed = false

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "release" -> { release(); result.success(null) }
                    "garment" -> result.success(infer("garment_region", call.arguments as ByteArray, 160, 16))
                    "locate" -> result.success(locate(call.arguments as ByteArray))
                    "type" -> result.success(infer("clothing_type", call.arguments as ByteArray, 224, 27))
                    "pattern" -> result.success(infer("clothing_pattern", call.arguments as ByteArray, 128, 6))
                    else -> result.notImplemented()
                }
            } catch (e: LinkageError) {
                result.error("clothing_runtime", "LiteRT runtime unavailable: ${e.javaClass.simpleName}", null)
            } catch (e: Exception) {
                result.error("clothing_inference", e.message, null)
            }
        }
    }

    private fun interpreter(model: String): Interpreter = models.getOrPut(model) {
            assets.openFd("$model.tflite").use { fd ->
                fd.createInputStream().use { stream ->
                    val weights = stream.channel.map(FileChannel.MapMode.READ_ONLY, fd.startOffset, fd.declaredLength)
                    Interpreter(weights, Interpreter.Options().setNumThreads(2).setCancellable(true))
                }
            }
        }

    private fun guarded(model: String, interpreter: Interpreter, run: () -> Unit) {
        val lock = Any()
        var running = true
        val timeout = watchdog.schedule({ synchronized(lock) {
            if (running) interpreter.setCancelled(true)
        } }, 8, java.util.concurrent.TimeUnit.SECONDS)
        android.os.Trace.beginSection("VisionPath/$model")
        try { run() }
        catch (e: Exception) { synchronized(lock) { running = false; models.remove(model); interpreter.close() }; throw e }
        finally {
            android.os.Trace.endSection()
            synchronized(lock) { running = false; timeout.cancel(false) }
        }
    }

    @Synchronized
    private fun locate(pixels: ByteArray): Map<String, Any>? {
        check(!closed)
        require(pixels.size == 320 * 320 * 3)
        val model = "clothing_locator"
        val detector = interpreter(model)
        require(detector.getInputTensor(0).shape().contentEquals(intArrayOf(1, 320, 320, 3)))
        require(detector.getOutputTensor(0).shape().contentEquals(intArrayOf(1, 100, 47)))
        require(detector.getOutputTensor(1).shape().contentEquals(intArrayOf(1, 100, 4)))
        val input = buffers.getOrPut(model) { ByteBuffer.allocateDirect(pixels.size * 4).order(ByteOrder.nativeOrder()) }
        input.clear()
        val mean = floatArrayOf(.485f, .456f, .406f)
        val std = floatArrayOf(.229f, .224f, .225f)
        for (i in pixels.indices) input.putFloat(((pixels[i].toInt() and 255) / 255f - mean[i % 3]) / std[i % 3])
        input.rewind()
        val scores = arrayOf(Array(100) { FloatArray(47) })
        val boxes = arrayOf(Array(100) { FloatArray(4) })
        guarded(model, detector) {
            detector.runForMultipleInputsOutputs(arrayOf(input), mapOf(0 to scores, 1 to boxes))
        }
        val names = listOf("shirt or blouse", "top", "sweater", "cardigan", "jacket", "vest",
            "trousers", "shorts", "skirt", "coat", "dress")
        var best = 0.0
        var selected: Map<String, Any>? = null
        for (i in scores[0].indices) {
            val row = scores[0][i]
            val cls = row.indices.maxBy { row[it] }
            if (cls !in names.indices) continue
            val prob = 1.0 / row.sumOf { kotlin.math.exp((it - row[cls]).toDouble()) }
            val (x,y,w,h) = boxes[0][i]
            val rank = prob * w * h
            if (prob < .80 || rank <= best || w*h < .10 || kotlin.math.abs(x-.5) > w/2 || kotlin.math.abs(y-.5) > h/2) continue
            best = rank
            selected = mapOf("type" to names[cls], "score" to prob,
                "left" to (x-.58*w).coerceIn(0.0,1.0), "top" to (y-.58*h).coerceIn(0.0,1.0),
                "right" to (x+.58*w).coerceIn(0.0,1.0), "bottom" to (y+.58*h).coerceIn(0.0,1.0))
        }
        return selected
    }

    @Synchronized
    private fun infer(model: String, pixels: ByteArray, size: Int, classes: Int): List<Double> {
        check(!closed)
        require(pixels.size == size * size * 3)
        val interpreter = interpreter(model)
        require(interpreter.getInputTensor(0).shape().contentEquals(intArrayOf(1,size,size,3)))
        require(interpreter.getOutputTensor(0).shape().contentEquals(intArrayOf(1,classes)))
        require(interpreter.getInputTensor(0).dataType() == org.tensorflow.lite.DataType.FLOAT32)
        require(interpreter.getOutputTensor(0).dataType() == org.tensorflow.lite.DataType.FLOAT32)
        val input = buffers.getOrPut(model) { ByteBuffer.allocateDirect(pixels.size * 4).order(ByteOrder.nativeOrder()) }
        input.clear()
        if (model == "garment_region") {
            for (pixel in pixels) input.putFloat((pixel.toInt() and 255).toFloat())
        } else {
            for (pixel in pixels) input.putFloat((pixel.toInt() and 255) / 127.5f - 1f)
        }
        input.rewind()
        val output = arrayOf(FloatArray(classes))
        guarded(model, interpreter) { interpreter.run(input, output) }
        return output[0].map { it.toDouble() }
    }

    @Synchronized
    private fun release() {
        models.values.forEach { it.close() }
        models.clear()
        buffers.clear()
    }

    @Synchronized
    fun close() {
        channel.setMethodCallHandler(null)
        closed = true
        watchdog.shutdownNow()
        release()
    }
}
