package com.nurai.nurai_mobile

import java.io.File
import java.io.FileInputStream

/**
 * JNI bridge for optional compiled `libnurai_llama.so` (llama.cpp GGUF + GBNF).
 * Loads safely on builds without native C++ libraries so the app degrades cleanly.
 */
object LlamaCppJniBridge {
    val isNativeLibraryLoaded: Boolean by lazy {
        try {
            System.loadLibrary("nurai_llama")
            true
        } catch (_: UnsatisfiedLinkError) {
            false
        }
    }

    fun isValidGgufFile(path: String): Boolean {
        if (path.isBlank()) return false
        val file = File(path)
        if (!file.isFile || file.length() < 4L) return false
        return try {
            FileInputStream(file).use { input ->
                val magic = ByteArray(4)
                val read = input.read(magic)
                read == 4 &&
                    magic[0] == 0x47.toByte() && // 'G'
                    magic[1] == 0x47.toByte() && // 'G'
                    magic[2] == 0x55.toByte() && // 'U'
                    magic[3] == 0x46.toByte()    // 'F'
            }
        } catch (_: Exception) {
            false
        }
    }

    fun runGbnf(
        modelPath: String,
        prompt: String,
        gbnfGrammar: String,
        maxTokens: Int,
        contextTokens: Int,
        temperature: Double,
    ): String {
        check(isNativeLibraryLoaded) {
            "Native libnurai_llama.so is not linked in this APK; rebuild with -PnuraiLlamaCppDir=<path>."
        }
        return nativeRunGbnf(
            modelPath = modelPath,
            prompt = prompt,
            gbnfGrammar = gbnfGrammar,
            maxTokens = maxTokens,
            contextTokens = contextTokens,
            temperature = temperature,
        )
    }

    fun cancelActiveRun() {
        if (isNativeLibraryLoaded) {
            nativeCancel()
        }
    }

    private external fun nativeRunGbnf(
        modelPath: String,
        prompt: String,
        gbnfGrammar: String,
        maxTokens: Int,
        contextTokens: Int,
        temperature: Double,
    ): String

    private external fun nativeCancel()
}
