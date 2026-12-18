import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:flutter/services.dart';
import 'package:guidance_data/guidance_data.dart';

/// Real device RAM/thermal/battery telemetry snapshot mapped to `DeviceRuntimeStatus`.
final class DeviceTelemetrySnapshot {
  const DeviceTelemetrySnapshot({
    required this.totalRamMb,
    required this.availableRamMb,
    required this.isMemoryUnderPressure,
    required this.isThermallyThrottled,
    required this.batteryPercent,
    required this.isLowBattery,
    required this.platform,
  });

  final int totalRamMb;
  final int availableRamMb;
  final bool isMemoryUnderPressure;
  final bool isThermallyThrottled;
  final int batteryPercent;
  final bool isLowBattery;
  final String platform;

  DeviceCapabilityTier get recommendedTier {
    if (totalRamMb >= 11000) return DeviceCapabilityTier.tier12GbExtendedLlm;
    if (totalRamMb >= 7000) return DeviceCapabilityTier.tier8GbStandardLlm;
    if (totalRamMb >= 5200) return DeviceCapabilityTier.tier6GbCompactLlm;
    if (totalRamMb >= 3600) return DeviceCapabilityTier.tier4GbSemanticOptional;
    return DeviceCapabilityTier.tier3GbLibraryOnly;
  }

  String get recommendedModelLabel {
    return switch (recommendedTier) {
      DeviceCapabilityTier.tier3GbLibraryOnly =>
        'Kaynak & Editör Kartı Modu (AI Modeli Önerilmez)',
      DeviceCapabilityTier.tier4GbSemanticOptional =>
        'Kaynak Modu + Hafif Anlamsal Arama (AI Modeli Kapalı)',
      DeviceCapabilityTier.tier6GbCompactLlm =>
        'Gemma 4 E2B veya Qwen3.5-2B (Q4)',
      DeviceCapabilityTier.tier8GbStandardLlm =>
        'Gemma 4 E2B / Qwen3.5-2B (Önerilen) veya 4B',
      DeviceCapabilityTier.tier12GbExtendedLlm =>
        'Qwen3.5-4B veya Gemma 4 E4B',
    };
  }

  DeviceRuntimeStatus toRuntimeStatus({required bool isLocalModelInstalled}) {
    return DeviceRuntimeStatus(
      tier: recommendedTier,
      isLocalModelInstalled: isLocalModelInstalled,
      isThermalThrottled: isThermallyThrottled || isMemoryUnderPressure,
      isLowPowerMode: isLowBattery,
    );
  }
}

abstract interface class DeviceTelemetryPort {
  Future<DeviceTelemetrySnapshot> readTelemetry();
}

/// Reports which native C++/AAR/XCFramework runtimes are linked in this binary.
final class NativeRuntimeCapabilities {
  const NativeRuntimeCapabilities({
    required this.llamaNativeLinked,
    required this.liteRtNativeLinked,
    required this.embedderNativeLinked,
    required this.platform,
  });

  final bool llamaNativeLinked;
  final bool liteRtNativeLinked;
  final bool embedderNativeLinked;
  final String platform;

  bool get hasAnyLlmRuntime => llamaNativeLinked || liteRtNativeLinked;

  String get summaryLabel {
    final active = <String>[
      if (liteRtNativeLinked) 'LiteRT-LM',
      if (llamaNativeLinked) 'llama.cpp',
      if (embedderNativeLinked) 'Nöral Embedder',
    ];
    if (active.isEmpty) {
      return 'Yerel AI motoru bağlı değil (Güvenli Kaynak Modu)';
    }
    return active.join(' · ');
  }
}

abstract interface class NativeRuntimeCapabilitiesPort {
  Future<NativeRuntimeCapabilities> readCapabilities();
}

final class MethodChannelRuntimeCapabilitiesBridge
    implements NativeRuntimeCapabilitiesPort {
  const MethodChannelRuntimeCapabilitiesBridge({
    MethodChannel channel = const MethodChannel('com.nurai/local_llm'),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<NativeRuntimeCapabilities> readCapabilities() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getRuntimeCapabilities',
      );
      if (raw != null && raw.isNotEmpty) {
        return NativeRuntimeCapabilities(
          llamaNativeLinked: (raw['llamaNativeLinked'] as bool?) ?? false,
          liteRtNativeLinked: (raw['liteRtNativeLinked'] as bool?) ?? false,
          embedderNativeLinked: (raw['embedderNativeLinked'] as bool?) ?? false,
          platform: (raw['platform'] as String?) ?? Platform.operatingSystem,
        );
      }
    } on MissingPluginException {
      // Desktop / headless test fallback below.
    } on PlatformException {
      // Graceful fallback below.
    }
    return NativeRuntimeCapabilities(
      llamaNativeLinked: false,
      liteRtNativeLinked: false,
      embedderNativeLinked: false,
      platform: Platform.operatingSystem,
    );
  }
}

/// Platform-channel telemetry adapter backed by Android `ActivityManager`/`PowerManager`
/// and iOS `ProcessInfo`/`os_proc_available_memory`.
final class MethodChannelDeviceTelemetryBridge implements DeviceTelemetryPort {
  const MethodChannelDeviceTelemetryBridge({
    MethodChannel channel = const MethodChannel('com.nurai/device_runtime'),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<DeviceTelemetrySnapshot> readTelemetry() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getDeviceTelemetry',
      );
      if (raw != null && raw.isNotEmpty) {
        return DeviceTelemetrySnapshot(
          totalRamMb: (raw['totalRamMb'] as num?)?.toInt() ?? 4096,
          availableRamMb: (raw['availableRamMb'] as num?)?.toInt() ?? 1536,
          isMemoryUnderPressure:
              (raw['isMemoryUnderPressure'] as bool?) ?? false,
          isThermallyThrottled:
              (raw['isThermallyThrottled'] as bool?) ?? false,
          batteryPercent: (raw['batteryPercent'] as num?)?.toInt() ?? 100,
          isLowBattery: (raw['isLowBattery'] as bool?) ?? false,
          platform: (raw['platform'] as String?) ?? Platform.operatingSystem,
        );
      }
    } on MissingPluginException {
      // Desktop / headless test fallback below.
    } on PlatformException {
      // Graceful fallback below.
    }

    return DeviceTelemetrySnapshot(
      totalRamMb: 4096,
      availableRamMb: 2048,
      isMemoryUnderPressure: false,
      isThermallyThrottled: false,
      batteryPercent: 100,
      isLowBattery: false,
      platform: Platform.operatingSystem,
    );
  }
}

/// Platform-channel bridge implementing `LlamaNativeRunnerPort` (`com.nurai/local_llm`).
final class MethodChannelLlamaRunner implements LlamaNativeRunnerPort {
  const MethodChannelLlamaRunner({
    required this.modelPath,
    MethodChannel channel = const MethodChannel('com.nurai/local_llm'),
  }) : _channel = channel;

  final String modelPath;
  final MethodChannel _channel;

  @override
  Future<bool> isModelLoaded() async {
    if (!File(modelPath).existsSync()) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'isLlamaReady',
            <String, Object?>{'modelPath': modelPath},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<String> runCompletionWithGbnf({
    required String modelPath,
    required String prompt,
    required String gbnfGrammar,
    required int maxTokens,
    required int contextTokens,
    required double temperature,
  }) async {
    final result = await _channel.invokeMethod<String>(
      'runLlamaGbnf',
      <String, Object?>{
        'modelPath': modelPath,
        'prompt': prompt,
        'gbnfGrammar': gbnfGrammar,
        'maxTokens': maxTokens,
        'contextTokens': contextTokens,
        'temperature': temperature,
      },
    );
    if (result == null || result.trim().isEmpty) {
      throw StateError('Empty llama.cpp response');
    }
    return result;
  }

  @override
  Future<void> cancelActiveRun() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (_) {
      // Best-effort cancellation.
    }
  }
}

/// Platform-channel bridge implementing `LiteRtPlatformBridgePort` (`com.nurai/local_llm`).
final class MethodChannelLiteRtBridge implements LiteRtPlatformBridgePort {
  const MethodChannelLiteRtBridge({
    required this.taskBundlePath,
    MethodChannel channel = const MethodChannel('com.nurai/local_llm'),
  }) : _channel = channel;

  final String taskBundlePath;
  final MethodChannel _channel;

  @override
  Future<bool> isPackageReady() async {
    if (!File(taskBundlePath).existsSync()) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'isLiteRtReady',
            <String, Object?>{'taskBundlePath': taskBundlePath},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<String> generateStructuredResponse({
    required String taskBundlePath,
    required String systemInstruction,
    required String userPayload,
    required String jsonSchema,
    required int maxOutputTokens,
  }) async {
    final result = await _channel.invokeMethod<String>(
      'runLiteRtStructured',
      <String, Object?>{
        'taskBundlePath': taskBundlePath,
        'systemInstruction': systemInstruction,
        'userPayload': userPayload,
        'jsonSchema': jsonSchema,
        'maxOutputTokens': maxOutputTokens,
      },
    );
    if (result == null || result.trim().isEmpty) {
      throw StateError('Empty LiteRT-LM response');
    }
    return result;
  }

  @override
  Future<void> abortSession() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (_) {
      // Best-effort abort.
    }
  }
}

/// Platform-channel bridge for ONNX Runtime / LiteRT neural semantic embeddings (`com.nurai/semantic_embedder`).
final class MethodChannelSemanticEmbeddingRunner
    implements NativeEmbeddingRunnerPort {
  const MethodChannelSemanticEmbeddingRunner({
    MethodChannel channel = const MethodChannel('com.nurai/semantic_embedder'),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<bool> isModelReady(String modelRevision) async {
    try {
      return await _channel.invokeMethod<bool>(
            'isModelReady',
            <String, Object?>{'modelRevision': modelRevision},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<List<double>> embedFloat32({
    required String modelRevision,
    required String inputText,
    required int targetDimensions,
  }) async {
    final raw = await _channel.invokeListMethod<dynamic>(
      'embedFloat32',
      <String, Object?>{
        'modelRevision': modelRevision,
        'inputText': inputText,
        'targetDimensions': targetDimensions,
      },
    );
    if (raw == null || raw.isEmpty) {
      throw StateError('Empty native semantic embedding output');
    }
    return raw.map((e) => (e as num).toDouble()).toList(growable: false);
  }
}

/// Scans `<modelsDir>` for installed `.litertlm`/`.task` (Gemma 4 E2B/E4B) or
/// `.gguf` (Qwen3.5-2B/4B) weights and routes deterministically to the right native adapter.
final class AutoSelectingLocalInferenceEngine
    implements LocalInferenceEnginePort {
  AutoSelectingLocalInferenceEngine({
    required this.modelsDirectory,
    LlamaNativeRunnerPort Function(String modelPath)? llamaFactory,
    LiteRtPlatformBridgePort Function(String bundlePath)? liteRtFactory,
  })  : _llamaFactory = llamaFactory ??
            ((path) => MethodChannelLlamaRunner(modelPath: path)),
        _liteRtFactory = liteRtFactory ??
            ((path) => MethodChannelLiteRtBridge(taskBundlePath: path));

  final Directory modelsDirectory;
  final LlamaNativeRunnerPort Function(String modelPath) _llamaFactory;
  final LiteRtPlatformBridgePort Function(String bundlePath) _liteRtFactory;

  List<File> listInstalledModelFiles() {
    if (!modelsDirectory.existsSync()) return const <File>[];
    final files = modelsDirectory
        .listSync()
        .whereType<File>()
        .where((f) {
          final lower = f.path.toLowerCase();
          return lower.endsWith('.litertlm') ||
              lower.endsWith('.task') ||
              lower.endsWith('.gguf');
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  bool get hasInstalledModelFile => listInstalledModelFiles().isNotEmpty;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    final files = listInstalledModelFiles();
    if (files.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure(
          'Yerel dil modeli dosyası yüklü değil; doğrulanmış kaynak ve editör kartı modu etkin.',
        ),
      );
    }

    // Prefer LiteRT-LM Gemma bundles first, then llama.cpp GGUF
    final preferred = files.firstWhere(
      (f) =>
          f.path.toLowerCase().endsWith('.litertlm') ||
          f.path.toLowerCase().endsWith('.task'),
      orElse: () => files.first,
    );

    final lower = preferred.path.toLowerCase();
    final LocalInferenceEnginePort delegate =
        (lower.endsWith('.litertlm') || lower.endsWith('.task'))
            ? LiteRtLmEngineAdapter(
                platformBridge: _liteRtFactory(preferred.path),
                taskBundlePath: preferred.path,
              )
            : LlamaCppGbnfEngineAdapter(
                nativeRunner: _llamaFactory(preferred.path),
                modelFilePath: preferred.path,
              );

    return delegate.generateConstrainedJson(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      jsonGrammarSchema: jsonGrammarSchema,
      maxOutputTokens: maxOutputTokens,
    );
  }
}
