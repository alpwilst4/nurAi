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
    this.cooldownDuration = const Duration(seconds: 45),
    DateTime Function()? clock,
  })  : _primary = primaryLlmResponder,
        _fallback = safeFallbackResponder,
        _clock = clock ?? DateTime.now;

  final GroundedResponderPort _primary;
  final GroundedResponderPort _fallback;
  final int maxConsecutiveFailures;
  final int maxAcceptableLatencyMs;
  final Duration cooldownDuration;
  final DateTime Function() _clock;

  int _consecutiveFailures = 0;
  bool _circuitOpen = false;
  DateTime? _openedAt;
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
    _openedAt = null;
    _tripReason = null;
  }

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    if (_circuitOpen) {
      final openedAt = _openedAt;
      final canHalfOpen = openedAt != null &&
          cooldownDuration > Duration.zero &&
          _clock().difference(openedAt) >= cooldownDuration;
      if (!canHalfOpen) {
        return _fallback.composeAnswer(request);
      }
      // Half-open probe after cooldown: let one request try recovery.
      _circuitOpen = false;
      _openedAt = null;
    }

    final sw = Stopwatch()..start();
    final res = await _primary.composeAnswer(request);
    sw.stop();
    _lastLatencyMs = sw.elapsedMilliseconds;

    if (res.isFailure) {
      _recordFailure('inference_failure');
      return _fallback.composeAnswer(request);
    }

    final effectiveLimitMs = switch (request.reasoningEffort) {
      ReasoningEffort.instant => maxAcceptableLatencyMs,
      ReasoningEffort.medium => maxAcceptableLatencyMs,
      ReasoningEffort.high => (maxAcceptableLatencyMs * 1.5).round(),
      ReasoningEffort.extraHigh => maxAcceptableLatencyMs * 2,
    };

    if (_lastLatencyMs! > effectiveLimitMs) {
      _recordFailure('latency_threshold_exceeded_${_lastLatencyMs}ms');
    } else {
      _consecutiveFailures = 0;
      _tripReason = null;
    }

    return res;
  }

  void _recordFailure(String reason) {
    _consecutiveFailures++;
    if (_consecutiveFailures >= maxConsecutiveFailures) {
      _circuitOpen = true;
      _openedAt = _clock();
      _tripReason = reason;
    }
  }
}
