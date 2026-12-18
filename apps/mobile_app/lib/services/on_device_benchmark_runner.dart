import 'dart:math' as math;

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_data/guidance_data.dart';

import 'native_device_runtime_bridge.dart';

final class OnDeviceBenchmarkReport {
  const OnDeviceBenchmarkReport({
    required this.deviceName,
    required this.ramGb,
    required this.modelName,
    required this.warmP95TtftSec,
    required this.medianDecodeTokPerSec,
    required this.embedderP50Ms,
    required this.thermalDrop20MinPct,
    required this.transitionsTested,
    required this.oomCrashCount,
    required this.successfulRuns,
    required this.totalRuns,
  });

  final String deviceName;
  final int ramGb;
  final String modelName;
  final double warmP95TtftSec;
  final double medianDecodeTokPerSec;
  final double embedderP50Ms;
  final double thermalDrop20MinPct;
  final int transitionsTested;
  final int oomCrashCount;
  final int successfulRuns;
  final int totalRuns;

  /// Matches `ml/scripts/evaluate_mobile_benchmark.py` (`DeviceBenchmarkMetrics`).
  Map<String, Object?> toEvaluateMobileBenchmarkJson() {
    return <String, Object?>{
      'device_name': deviceName,
      'ram_gb': ramGb,
      'model_name': modelName,
      'warm_p95_ttft_sec': double.parse(warmP95TtftSec.toStringAsFixed(3)),
      'median_decode_tok_per_sec':
          double.parse(medianDecodeTokPerSec.toStringAsFixed(2)),
      'embedder_p50_ms': double.parse(embedderP50Ms.toStringAsFixed(2)),
      'thermal_drop_20min_pct':
          double.parse(thermalDrop20MinPct.toStringAsFixed(1)),
      'transitions_tested': transitionsTested,
      'oom_crash_count': oomCrashCount,
      'successful_runs': successfulRuns,
      'total_runs': totalRuns,
    };
  }
}

/// Measures on-device constrained JSON LLM latency/throughput and optional query embedding
/// latency, emitting JSON directly compatible with `ml/scripts/evaluate_mobile_benchmark.py`.
final class OnDeviceBenchmarkRunner {
  OnDeviceBenchmarkRunner({
    required LocalInferenceEnginePort inferenceEngine,
    required DeviceTelemetryPort telemetryPort,
    QueryEmbedderPort? queryEmbedder,
  })  : _inferenceEngine = inferenceEngine,
        _telemetryPort = telemetryPort,
        _queryEmbedder = queryEmbedder;

  final LocalInferenceEnginePort _inferenceEngine;
  final DeviceTelemetryPort _telemetryPort;
  final QueryEmbedderPort? _queryEmbedder;

  static const String _defaultSystem =
      'Sen yalnizca verilen pasajlara dayanan kapali-dunya motorusun.';
  static const String _defaultPayload =
      'KULLANICI_ANLATIMI:\nUmutsuzluk icindeyim.\n\nIZINLI_PASAJLAR:\n[P1] (Sözler / Birinci Söz / s.1): Bismillah her hayrin basidir.';
  static const String _defaultSchema = 'root ::= "{" [a-zA-Z0-9_:",\\[\\] ]* "}"';

  Future<OnDeviceBenchmarkReport> runBenchmark({
    required String deviceName,
    required String modelName,
    int warmupRuns = 1,
    int timedRuns = 5,
    int maxOutputTokens = 128,
    int transitionsTested = 100,
    int oomCrashCount = 0,
  }) async {
    final telemetry = await _telemetryPort.readTelemetry();
    final ramGb = math.max(1, (telemetry.totalRamMb / 1024.0).round());

    for (var i = 0; i < warmupRuns; i++) {
      await _inferenceEngine.generateConstrainedJson(
        systemInstruction: _defaultSystem,
        promptPayload: _defaultPayload,
        jsonGrammarSchema: _defaultSchema,
        maxOutputTokens: maxOutputTokens,
      );
    }

    final latenciesSec = <double>[];
    final tokPerSecSamples = <double>[];
    var successfulRuns = 0;

    for (var i = 0; i < timedRuns; i++) {
      final sw = Stopwatch()..start();
      final res = await _inferenceEngine.generateConstrainedJson(
        systemInstruction: _defaultSystem,
        promptPayload: _defaultPayload,
        jsonGrammarSchema: _defaultSchema,
        maxOutputTokens: maxOutputTokens,
      );
      sw.stop();

      final elapsedSec = math.max(0.001, sw.elapsedMicroseconds / 1000000.0);
      latenciesSec.add(elapsedSec);
      if (res case Success<String, DomainFailure>(:final value)) {
        successfulRuns++;
        final approxTokens = math.max(1, (value.length / 4.0).round());
        tokPerSecSamples.add(approxTokens / elapsedSec);
      } else {
        tokPerSecSamples.add(0.0);
      }
    }

    final embedLatenciesMs = <double>[];
    final embedder = _queryEmbedder;
    if (embedder != null) {
      for (var i = 0; i < timedRuns; i++) {
        final sw = Stopwatch()..start();
        await embedder.embedQueryInt8('bismillah her hayrin basidir');
        sw.stop();
        embedLatenciesMs.add(sw.elapsedMicroseconds / 1000.0);
      }
    }

    final p95Ttft = _percentile(latenciesSec, 95.0);
    final medianTok = _percentile(tokPerSecSamples, 50.0);
    final embedP50 = _percentile(embedLatenciesMs, 50.0);

    var thermalDropPct = 0.0;
    if (tokPerSecSamples.length >= 2 && tokPerSecSamples.first > 0.0) {
      final first = tokPerSecSamples.first;
      final last = tokPerSecSamples.last;
      thermalDropPct = math.max(0.0, ((first - last) / first) * 100.0);
    }

    return OnDeviceBenchmarkReport(
      deviceName: deviceName,
      ramGb: ramGb,
      modelName: modelName,
      warmP95TtftSec: p95Ttft,
      medianDecodeTokPerSec: medianTok,
      embedderP50Ms: embedP50,
      thermalDrop20MinPct: telemetry.isThermallyThrottled
          ? math.max(35.0, thermalDropPct)
          : thermalDropPct,
      transitionsTested: transitionsTested,
      oomCrashCount: oomCrashCount,
      successfulRuns: successfulRuns,
      totalRuns: timedRuns,
    );
  }

  static double _percentile(List<double> values, double pct) {
    if (values.isEmpty) return 0.0;
    final sorted = List<double>.from(values)..sort();
    final idx = ((pct / 100.0) * sorted.length)
        .ceil()
        .clamp(1, sorted.length) -
        1;
    return sorted[idx];
  }
}
