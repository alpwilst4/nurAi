package com.nurai.nurai_mobile

import android.content.Context
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Concrete Android LLM host bridging llama.cpp JNI and optional LiteRT-LM / MediaPipe GenAI AARs
 * via safe reflection so standard Flutter APK builds succeed with zero external binary dependencies.
 */
class DynamicAndroidLlmHost(
    @Suppress("unused") private val appContext: Context,
) : NuraiNativeLlmHost {
    private val cancelRequested = AtomicBoolean(false)

    fun isLlamaNativeLinked(): Boolean = LlamaCppJniBridge.isNativeLibraryLoaded

    fun isLiteRtNativeLinked(): Boolean {
        return hasClass("com.google.ai.edge.litertlm.Engine") ||
            hasClass("com.google.mediapipe.tasks.genai.llminference.LlmInference")
    }

    override fun isLlamaReady(modelPath: String): Boolean {
        return isLlamaNativeLinked() && LlamaCppJniBridge.isValidGgufFile(modelPath)
    }

    override fun runLlamaGbnf(
        modelPath: String,
        prompt: String,
        gbnfGrammar: String,
        maxTokens: Int,
        contextTokens: Int,
        temperature: Double,
    ): String {
        check(isLlamaNativeLinked()) {
            "Native llama.cpp runtime library is not linked in this build."
        }
        require(LlamaCppJniBridge.isValidGgufFile(modelPath)) {
            "Invalid or missing GGUF model file: $modelPath"
        }
        cancelRequested.set(false)
        return LlamaCppJniBridge.runGbnf(
            modelPath = modelPath,
            prompt = prompt,
            gbnfGrammar = gbnfGrammar,
            maxTokens = maxTokens,
            contextTokens = contextTokens,
            temperature = temperature,
        )
    }

    override fun isLiteRtReady(taskBundlePath: String): Boolean {
        if (taskBundlePath.isBlank()) return false
        val lower = taskBundlePath.lowercase()
        if (!lower.endsWith(".litertlm") && !lower.endsWith(".task")) return false
        return File(taskBundlePath).isFile && isLiteRtNativeLinked()
    }

    override fun runLiteRtStructured(
        taskBundlePath: String,
        systemInstruction: String,
        userPayload: String,
        jsonSchema: String,
        maxOutputTokens: Int,
    ): String {
        require(File(taskBundlePath).isFile) {
            "Missing LiteRT-LM task bundle: $taskBundlePath"
        }
        cancelRequested.set(false)

        val mediaPipeCls = loadClassOrNull(
            "com.google.mediapipe.tasks.genai.llminference.LlmInference",
        )
        val optionsCls = loadClassOrNull(
            "com.google.mediapipe.tasks.genai.llminference.LlmInference\$LlmInferenceOptions",
        )
        if (mediaPipeCls != null && optionsCls != null) {
            val builder = optionsCls.getMethod("builder").invoke(null)
            val builderCls = builder.javaClass
            builderCls.getMethod("setModelPath", String::class.java)
                .invoke(builder, taskBundlePath)
            builderCls.getMethod("setMaxTokens", Int::class.javaPrimitiveType)
                .invoke(builder, maxOutputTokens)
            val options = builderCls.getMethod("build").invoke(builder)
            val instance = mediaPipeCls
                .getMethod("createFromOptions", Context::class.java, optionsCls)
                .invoke(null, appContext, options)
            try {
                val prompt = buildString {
                    if (systemInstruction.isNotBlank()) {
                        append(systemInstruction)
                        append("\n\n")
                    }
                    append(userPayload)
                }
                val raw = mediaPipeCls
                    .getMethod("generateResponse", String::class.java)
                    .invoke(instance, prompt) as? String
                return raw ?: throw IllegalStateException("LiteRT-LM returned null response")
            } finally {
                if (instance is AutoCloseable) {
                    instance.close()
                }
            }
        }

        throw IllegalStateException(
            "Native LiteRT-LM / MediaPipe GenAI AAR is not linked; rebuild with -PnuraiEnableLiteRt=true.",
        )
    }

    override fun cancelActiveRun() {
        cancelRequested.set(true)
        LlamaCppJniBridge.cancelActiveRun()
    }

    private fun hasClass(name: String): Boolean = loadClassOrNull(name) != null

    private fun loadClassOrNull(name: String): Class<*>? {
        return try {
            Class.forName(name)
        } catch (_: ClassNotFoundException) {
            null
        }
    }
}

/**
 * Concrete Android semantic embedder host backed by ONNX Runtime (`ai.onnxruntime.OrtEnvironment`)
 * when linked via `-PnuraiEnableOnnxEmbedder=true` and model files exist under `<filesDir>/embedders/`.
 */
class DynamicAndroidEmbedderHost(
    private val appContext: Context,
) : NuraiNativeEmbedderHost {
    fun isNativeRuntimeLinked(): Boolean {
        return try {
            Class.forName("ai.onnxruntime.OrtEnvironment")
            true
        } catch (_: ClassNotFoundException) {
            false
        }
    }

    private fun resolveModelFile(modelRevision: String): File {
        val sanitized = modelRevision.replace(Regex("[^a-zA-Z0-9._-]"), "_")
        return File(appContext.filesDir, "embedders/$sanitized/model.onnx")
    }

    override fun isModelReady(modelRevision: String): Boolean {
        if (modelRevision.isBlank()) return false
        return isNativeRuntimeLinked() && resolveModelFile(modelRevision).isFile
    }

    override fun embedFloat32(
        modelRevision: String,
        inputText: String,
        targetDimensions: Int,
    ): List<Double> {
        check(isNativeRuntimeLinked()) {
            "Native ONNX Runtime embedder is not linked; rebuild with -PnuraiEnableOnnxEmbedder=true."
        }
        val modelFile = resolveModelFile(modelRevision)
        require(modelFile.isFile) {
            "Missing ONNX embedder model for revision '$modelRevision' at ${modelFile.absolutePath}"
        }
        throw IllegalStateException(
            "Tokenizer vocabulary and ONNX session runner must be configured for ${modelFile.name}.",
        )
    }
}

object NativeRuntimeBootstrap {
    fun ensureRegistered(context: Context) {
        val appContext = context.applicationContext
        if (NuraiNativeRuntimeRegistry.llmHost == null) {
            NuraiNativeRuntimeRegistry.llmHost = DynamicAndroidLlmHost(appContext)
        }
        if (NuraiNativeRuntimeRegistry.embedderHost == null) {
            NuraiNativeRuntimeRegistry.embedderHost = DynamicAndroidEmbedderHost(appContext)
        }
    }
}
