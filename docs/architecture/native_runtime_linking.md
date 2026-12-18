# Native Mobile Runtime Linking & Benchmark Guide

The Flutter app (`apps/mobile_app`) ships with safe dynamic runtime bridges on both Android and iOS so standard debug/CI builds succeed with zero external C++ checkouts or proprietary AAR/XCFramework downloads, and automatically degrade to **Verified Source + Editor Card Mode** when native weights or runtime libraries are absent.

## 1. Android Linking (`apps/mobile_app/android/app/build.gradle.kts`)

Pass optional Gradle properties when building an APK/AAB with native runtimes:

- **llama.cpp GGUF + GBNF JNI (`libnurai_llama.so`):**
  ```bash
  flutter build apk --release \
    --android-project-arg nuraiLlamaCppDir=/absolute/path/to/llama.cpp
  ```
  Compiles `src/main/cpp/nurai_llama_jni.cpp` against `llama` with `-DNURAI_HAS_LLAMA_CPP=1`.
- **LiteRT-LM / MediaPipe GenAI AAR:**
  ```bash
  flutter build apk --release -PnuraiEnableLiteRt=true
  ```
- **ONNX Runtime Neural Embedder:**
  ```bash
  flutter build apk --release -PnuraiEnableOnnxEmbedder=true
  ```
  Place ONNX embedder weights at `<appFilesDir>/embedders/<model_revision>/model.onnx`.

All heavy inference and embedding calls are dispatched off the Android UI thread via a dedicated `ExecutorService` in `MainActivity.kt`.

## 2. iOS Linking (`apps/mobile_app/ios/Runner/AppDelegate.swift`)

`AppDelegate.swift` resolves C-ABI symbols dynamically via `dlsym(dlopen(nil, RTLD_NOW), ...)` declared in `ios/Runner/nurai_llama_bridge.h`:

- `nurai_llama_run_gbnf(...)` / `nurai_llama_free_string(...)` / `nurai_llama_cancel()`
- `nurai_embed_float32(...)` (or CoreML `model.mlmodelc` under `<ApplicationSupport>/embedders/<model_revision>/`)

Link `llama.xcframework` (exposing those C symbols) into the `Runner` target in Xcode; no Swift source changes are required. Heavy calls execute on the serial `com.nurai.native_inference` `DispatchQueue`.

## 3. On-Device Benchmark Gate

Run `OnDeviceBenchmarkRunner` on target hardware, export `toEvaluateMobileBenchmarkJson()`, and verify against the release gate:

```bash
python3 ml/scripts/evaluate_mobile_benchmark.py \
  --input-json device_benchmark.json \
  --fail-on-reject
```
