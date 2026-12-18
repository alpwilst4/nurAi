package com.nurai.nurai_mobile

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, DEVICE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceTelemetry" -> result.success(readDeviceTelemetry())
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, LLM_CHANNEL).setMethodCallHandler { call, result ->
            val host = NuraiNativeRuntimeRegistry.llmHost
            when (call.method) {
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
                    try {
                        val output = host.runLlamaGbnf(
                            modelPath = call.argument<String>("modelPath").orEmpty(),
                            prompt = call.argument<String>("prompt").orEmpty(),
                            gbnfGrammar = call.argument<String>("gbnfGrammar").orEmpty(),
                            maxTokens = call.argument<Int>("maxTokens") ?: 256,
                            contextTokens = call.argument<Int>("contextTokens") ?: 2048,
                            temperature = call.argument<Double>("temperature") ?: 0.0,
                        )
                        result.success(output)
                    } catch (e: Exception) {
                        result.error("INFERENCE_ERROR", e.message, null)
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
                    try {
                        val output = host.runLiteRtStructured(
                            taskBundlePath = call.argument<String>("taskBundlePath").orEmpty(),
                            systemInstruction = call.argument<String>("systemInstruction").orEmpty(),
                            userPayload = call.argument<String>("userPayload").orEmpty(),
                            jsonSchema = call.argument<String>("jsonSchema").orEmpty(),
                            maxOutputTokens = call.argument<Int>("maxOutputTokens") ?: 256,
                        )
                        result.success(output)
                    } catch (e: Exception) {
                        result.error("INFERENCE_ERROR", e.message, null)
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
                    try {
                        val vec = host.embedFloat32(
                            modelRevision = call.argument<String>("modelRevision").orEmpty(),
                            inputText = call.argument<String>("inputText").orEmpty(),
                            targetDimensions = call.argument<Int>("targetDimensions") ?: 256,
                        )
                        result.success(vec)
                    } catch (e: Exception) {
                        result.error("EMBED_ERROR", e.message, null)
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
}
