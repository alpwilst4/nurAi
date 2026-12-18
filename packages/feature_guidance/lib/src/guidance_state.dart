import 'package:guidance_domain/guidance_domain.dart';

sealed class GuidanceState {
  const GuidanceState({
    this.anchorThemeCodes = const <String>[],
    this.turnCount = 0,
  });

  /// Preserves ONLY safe theme codes for Stateless Re-Grounding (never previous AI output).
  final List<String> anchorThemeCodes;
  final int turnCount;
}

final class GuidanceIdle extends GuidanceState {
  const GuidanceIdle() : super();
}

final class GuidanceProcessing extends GuidanceState {
  const GuidanceProcessing({
    required super.anchorThemeCodes,
    required super.turnCount,
  });
}

final class GuidanceAnswered extends GuidanceState {
  const GuidanceAnswered({
    required this.answer,
    required super.anchorThemeCodes,
    required super.turnCount,
  });

  final GroundedAnswer answer;
}

final class GuidanceError extends GuidanceState {
  const GuidanceError({
    required this.message,
    required super.anchorThemeCodes,
    required super.turnCount,
  });

  final String message;
}
