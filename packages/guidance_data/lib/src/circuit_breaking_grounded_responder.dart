import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

/// Immutable snapshot of local LLM runtime health (kept strictly on-device).
final class LocalAiHealthSnapshot {
  const LocalAiHealthSnapshot({
    required this.consecutiveFailures,
    required this.isCircuitOpen,
    required this.lastLatencyMs,
    this.tripReason,
    this.lastFailureMessage,
  });

  final int consecutiveFailures;
  final bool isCircuitOpen;
  final int? lastLatencyMs;
  final String? tripReason;
  final String? lastFailureMessage;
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
    this.cooldownDuration,
    DateTime Function()? nowProvider,
  })  : _primary = primaryLlmResponder,
        _fallback = safeFallbackResponder,
        _nowProvider = nowProvider ?? _defaultNowUtc;

  static DateTime _defaultNowUtc() => DateTime.now().toUtc();

  final GroundedResponderPort _primary;
  final GroundedResponderPort _fallback;
  final int maxConsecutiveFailures;
  final int maxAcceptableLatencyMs;
  final Duration? cooldownDuration;
  final DateTime Function() _nowProvider;

  int _consecutiveFailures = 0;
  bool _circuitOpen = false;
  int? _lastLatencyMs;
  String? _tripReason;
  String? _lastFailureMessage;
  DateTime? _openedAtUtc;

  LocalAiHealthSnapshot get healthSnapshot => LocalAiHealthSnapshot(
        consecutiveFailures: _consecutiveFailures,
        isCircuitOpen: _circuitOpen,
        lastLatencyMs: _lastLatencyMs,
        tripReason: _tripReason,
        lastFailureMessage: _lastFailureMessage,
      );

  void resetCircuit() {
    _consecutiveFailures = 0;
    _circuitOpen = false;
    _tripReason = null;
    _lastFailureMessage = null;
    _openedAtUtc = null;
  }

  bool get _canAttemptHalfOpenProbe {
    final cooldown = cooldownDuration;
    final openedAt = _openedAtUtc;
    if (!_circuitOpen || cooldown == null || openedAt == null) {
      return false;
    }
    return _nowProvider().difference(openedAt) >= cooldown;
  }

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    final wasHalfOpenProbe = _canAttemptHalfOpenProbe;
    if (_circuitOpen && !wasHalfOpenProbe) {
      return _fallback.composeAnswer(request);
    }

    final sw = Stopwatch()..start();
    final res = await _primary.composeAnswer(request);
    sw.stop();
    _lastLatencyMs = sw.elapsedMilliseconds;

    if (res case FailureResult<GroundedAnswer, DomainFailure>(:final failure)) {
      _lastFailureMessage = failure.message;
      if (wasHalfOpenProbe) {
        _circuitOpen = true;
        _tripReason = 'inference_failure';
        _openedAtUtc = _nowProvider();
      } else {
        _recordFailure('inference_failure');
      }
      return _fallback.composeAnswer(request);
    }

    if (wasHalfOpenProbe) {
      _circuitOpen = false;
      _tripReason = null;
      _openedAtUtc = null;
    }
    _lastFailureMessage = null;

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
      _openedAtUtc = _nowProvider();
    }
  }
}
