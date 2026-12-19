package com.nurai.nurai_mobile

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.zip.GZIPInputStream

/**
 * Pluggable native inference runtime hooks for compiled Android LiteRT-LM AAR
 * (Gemma 4 E2B/E4B) and llama.cpp JNI (Qwen3.5-2B/4B GGUF).
 */
interface NuraiNativeLlmHost {
    fun isLlamaReady(modelPath: String): Boolean
    fun runLlamaGbnf(
        modelPath: String,
        prompt: String,
        gbnfGrammar: String,
        maxTokens: Int,
        contextTokens: Int,
        temperature: Double,
    ): String

    fun isLiteRtReady(taskBundlePath: String): Boolean
    fun runLiteRtStructured(
        taskBundlePath: String,
        systemInstruction: String,
        userPayload: String,
        jsonSchema: String,
        maxOutputTokens: Int,
    ): String

    fun cancelActiveRun()
}

interface NuraiNativeEmbedderHost {
    fun isModelReady(modelRevision: String): Boolean
    fun embedFloat32(
        modelRevision: String,
        inputText: String,
        targetDimensions: Int,
    ): List<Double>
}

object NuraiNativeRuntimeRegistry {
    @Volatile
    var llmHost: NuraiNativeLlmHost? = null

    @Volatile
    var embedderHost: NuraiNativeEmbedderHost? = null
}

class MainActivity : FlutterActivity() {
    companion object {
        private const val DEVICE_CHANNEL = "com.nurai/device_runtime"
        private const val LLM_CHANNEL = "com.nurai/local_llm"
        private const val EMBEDDER_CHANNEL = "com.nurai/semantic_embedder"
    }

    private val inferenceExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val ioExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onDestroy() {
        inferenceExecutor.shutdownNow()
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        NativeRuntimeBootstrap.ensureRegistered(applicationContext)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, DEVICE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceTelemetry" -> result.success(readDeviceTelemetry())
                "openAuthBrowser" -> {
                    val rawUrl = call.argument<String>("url").orEmpty()
                    result.success(launchBrowserUrl(rawUrl, preferCustomTab = true))
                }
                "closeAuthBrowser" -> result.success(true)
                "openExternalUrl" -> {
                    val rawUrl = call.argument<String>("url").orEmpty()
                    result.success(launchBrowserUrl(rawUrl, preferCustomTab = false))
                }
                "extractBundledAsset" -> {
                    val assetKey = call.argument<String>("assetKey").orEmpty()
                    val destPath = call.argument<String>("destPath").orEmpty()
                    val gunzip = call.argument<Boolean>("gunzip") ?: false
                    if (assetKey.isEmpty() || destPath.isEmpty()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    ioExecutor.execute {
                        val ok = extractFlutterAssetToFile(
                            assetKey = assetKey,
                            destPath = destPath,
                            gunzip = gunzip,
                        )
                        mainHandler.post { result.success(ok) }
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, LLM_CHANNEL).setMethodCallHandler { call, result ->
            val host = NuraiNativeRuntimeRegistry.llmHost
            when (call.method) {
                "getRuntimeCapabilities" -> {
                    val dynamicLlm = host as? DynamicAndroidLlmHost
                    val dynamicEmbedder =
                        NuraiNativeRuntimeRegistry.embedderHost as? DynamicAndroidEmbedderHost
                    result.success(
                        mapOf(
                            "llamaNativeLinked" to (dynamicLlm?.isLlamaNativeLinked() == true),
                            "liteRtNativeLinked" to (dynamicLlm?.isLiteRtNativeLinked() == true),
                            "embedderNativeLinked" to (dynamicEmbedder?.isNativeRuntimeLinked() == true),
                            "platform" to "android",
                        ),
                    )
                }
                "isLlamaReady" -> {
                    val path = call.argument<String>("modelPath").orEmpty()
                    val ready = path.isNotEmpty() && File(path).exists() && (host?.isLlamaReady(path) == true)
                    result.success(ready)
                }
                "runLlamaGbnf" -> {
                    if (host == null) {
                        result.error("UNAVAILABLE", "Native llama.cpp runtime library is not linked in this build.", null)
                        return@setMethodCallHandler
                    }
                    val modelPath = call.argument<String>("modelPath").orEmpty()
                    val prompt = call.argument<String>("prompt").orEmpty()
                    val gbnfGrammar = call.argument<String>("gbnfGrammar").orEmpty()
                    val maxTokens = call.argument<Int>("maxTokens") ?: 256
                    val contextTokens = call.argument<Int>("contextTokens") ?: 2048
                    val temperature = call.argument<Double>("temperature") ?: 0.0
                    inferenceExecutor.execute {
                        try {
                            val output = host.runLlamaGbnf(
                                modelPath = modelPath,
                                prompt = prompt,
                                gbnfGrammar = gbnfGrammar,
                                maxTokens = maxTokens,
                                contextTokens = contextTokens,
                                temperature = temperature,
                            )
                            mainHandler.post { result.success(output) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("INFERENCE_ERROR", e.message, null) }
                        }
                    }
                }
                "isLiteRtReady" -> {
                    val path = call.argument<String>("taskBundlePath").orEmpty()
                    val ready = path.isNotEmpty() && File(path).exists() && (host?.isLiteRtReady(path) == true)
                    result.success(ready)
                }
                "runLiteRtStructured" -> {
                    if (host == null) {
                        result.error("UNAVAILABLE", "Native LiteRT-LM runtime library is not linked in this build.", null)
                        return@setMethodCallHandler
                    }
                    val taskBundlePath = call.argument<String>("taskBundlePath").orEmpty()
                    val systemInstruction = call.argument<String>("systemInstruction").orEmpty()
                    val userPayload = call.argument<String>("userPayload").orEmpty()
                    val jsonSchema = call.argument<String>("jsonSchema").orEmpty()
                    val maxOutputTokens = call.argument<Int>("maxOutputTokens") ?: 256
                    inferenceExecutor.execute {
                        try {
                            val output = host.runLiteRtStructured(
                                taskBundlePath = taskBundlePath,
                                systemInstruction = systemInstruction,
                                userPayload = userPayload,
                                jsonSchema = jsonSchema,
                                maxOutputTokens = maxOutputTokens,
                            )
                            mainHandler.post { result.success(output) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("INFERENCE_ERROR", e.message, null) }
                        }
                    }
                }
                "cancel" -> {
                    host?.cancelActiveRun()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, EMBEDDER_CHANNEL).setMethodCallHandler { call, result ->
            val host = NuraiNativeRuntimeRegistry.embedderHost
            when (call.method) {
                "isModelReady" -> {
                    val rev = call.argument<String>("modelRevision").orEmpty()
                    result.success(host?.isModelReady(rev) == true)
                }
                "embedFloat32" -> {
                    if (host == null) {
                        result.error("UNAVAILABLE", "Native ONNX/LiteRT embedder runtime not linked.", null)
                        return@setMethodCallHandler
                    }
                    val modelRevision = call.argument<String>("modelRevision").orEmpty()
                    val inputText = call.argument<String>("inputText").orEmpty()
                    val targetDimensions = call.argument<Int>("targetDimensions") ?: 256
                    inferenceExecutor.execute {
                        try {
                            val vec = host.embedFloat32(
                                modelRevision = modelRevision,
                                inputText = inputText,
                                targetDimensions = targetDimensions,
                            )
                            mainHandler.post { result.success(vec) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("EMBED_ERROR", e.message, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun readDeviceTelemetry(): Map<String, Any> {
        val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memInfo = ActivityManager.MemoryInfo()
        activityManager.getMemoryInfo(memInfo)

        val totalRamMb = (memInfo.totalMem / (1024L * 1024L)).toInt()
        val availableRamMb = (memInfo.availMem / (1024L * 1024L)).toInt()

        var thermallyThrottled = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
            val status = powerManager.currentThermalStatus
            thermallyThrottled = status >= PowerManager.THERMAL_STATUS_SEVERE
        }

        val batteryIntent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = batteryIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = batteryIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val batteryPct = if (level >= 0 && scale > 0) (level * 100) / scale else 100

        return mapOf(
            "totalRamMb" to totalRamMb,
            "availableRamMb" to availableRamMb,
            "isMemoryUnderPressure" to memInfo.lowMemory,
            "isThermallyThrottled" to thermallyThrottled,
            "batteryPercent" to batteryPct,
            "isLowBattery" to (batteryPct in 0..14),
            "platform" to "android",
        )
    }

    private fun launchBrowserUrl(rawUrl: String, preferCustomTab: Boolean): Boolean {
        val uri = runCatching { Uri.parse(rawUrl) }.getOrNull() ?: return false
        val scheme = uri.scheme?.lowercase()
        if (scheme != "https" && scheme != "http") return false
        val intent = Intent(Intent.ACTION_VIEW, uri).apply {
            if (preferCustomTab) {
                // Triggers Android Chrome Custom Tabs in-app sheet when available,
                // falling back gracefully to the system browser otherwise.
                val extras = Bundle().apply {
                    putBinder("android.support.customtabs.extra.SESSION", null)
                }
                putExtras(extras)
            }
        }
        return runCatching {
            startActivity(intent)
            true
        }.getOrDefault(false)
    }

    private fun extractFlutterAssetToFile(
        assetKey: String,
        destPath: String,
        gunzip: Boolean,
    ): Boolean {
        val destFile = File(destPath)
        val tempFile = File("$destPath.seed")
        return try {
            destFile.parentFile?.mkdirs()
            applicationContext.assets.open("flutter_assets/$assetKey").use { rawIn ->
                val inputStream = if (gunzip) GZIPInputStream(rawIn, 64 * 1024) else rawIn
                inputStream.use { streamIn ->
                    FileOutputStream(tempFile).use { out ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = streamIn.read(buffer)
                            if (read <= 0) break
                            out.write(buffer, 0, read)
                        }
                        out.flush()
                    }
                }
            }
            if (destFile.exists()) {
                destFile.delete()
            }
            if (!tempFile.renameTo(destFile)) {
                tempFile.copyTo(destFile, overwrite = true)
                tempFile.delete()
            }
            destFile.exists() && destFile.length() > 0L
        } catch (_: FileNotFoundException) {
            tempFile.delete()
            false
        } catch (_: Exception) {
            tempFile.delete()
            false
        }
    }
}
