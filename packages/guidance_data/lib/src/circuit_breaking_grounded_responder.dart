import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

/// Immutable snapshot of local LLM runtime health (kept strictly on-device).
final class LocalAiHealthSnapshot {
  const LocalAiHealthSnapshot({
    required this.consecutiveFailures,
    required this.isCircuitOpen,
    required this.lastLatencyMs,
    this.tripReason,
  });

  final int consecutiveFailures;
  final bool isCircuitOpen;
  final int? lastLatencyMs;
  final String? tripReason;
}

/// OCP + LSP Decorator wrapping any LocalLlmGroundedResponder with automatic
/// latency/failure/OOM circuit breaking (PDF Section 09.1 safety thresholds).
/// When tripped, immediately falls back to EditorCardOnlyResponder so the app never stalls.
final class CircuitBreakingGroundedResponder implements GroundedResponderPort {
  CircuitBreakingGroundedResponder({
    required GroundedResponderPort primaryLlmResponder,
    required GroundedResponderPort safeFallbackResponder,
    this.maxConsecutiveFailures = 2,
    this.maxAcceptableLatencyMs = 8000,
  })  : _primary = primaryLlmResponder,
        _fallback = safeFallbackResponder;

  final GroundedResponderPort _primary;
  final GroundedResponderPort _fallback;
  final int maxConsecutiveFailures;
  final int maxAcceptableLatencyMs;

  int _consecutiveFailures = 0;
  bool _circuitOpen = false;
  int? _lastLatencyMs;
  String? _tripReason;

  LocalAiHealthSnapshot get healthSnapshot => LocalAiHealthSnapshot(
        consecutiveFailures: _consecutiveFailures,
        isCircuitOpen: _circuitOpen,
        lastLatencyMs: _lastLatencyMs,
        tripReason: _tripReason,
      );

  void resetCircuit() {
    _consecutiveFailures = 0;
    _circuitOpen = false;
    _tripReason = null;
  }

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    if (_circuitOpen) {
      return _fallback.composeAnswer(request);
    }

    final sw = Stopwatch()..start();
    final res = await _primary.composeAnswer(request);
    sw.stop();
    _lastLatencyMs = sw.elapsedMilliseconds;

    if (res.isFailure) {
      _recordFailure('inference_failure');
      return _fallback.composeAnswer(request);
    }

    if (_lastLatencyMs! > maxAcceptableLatencyMs) {
      _recordFailure('latency_threshold_exceeded_${_lastLatencyMs}ms');
    } else {
      _consecutiveFailures = 0;
    }

    return res;
  }

  void _recordFailure(String reason) {
    _consecutiveFailures++;
    if (_consecutiveFailures >= maxConsecutiveFailures) {
      _circuitOpen = true;
      _tripReason = reason;
    }
  }
}
