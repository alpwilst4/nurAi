import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

sealed class GuidanceState {
  const GuidanceState({
    this.anchorThemeCodes = const <String>[],
    this.turnCount = 0,
    this.anchorUserText,
    this.shownPassageIds = const <PassageId>[],
    this.lastTurnPassageIds = const <PassageId>[],
    this.shownCardIds = const <String>[],
    this.continuationPivotPassageId,
  });

  /// Preserves ONLY safe deterministic grounding metadata for Stateless Re-Grounding
  /// (never previous AI-generated text).
  final List<String> anchorThemeCodes;
  final int turnCount;
  final String? anchorUserText;
  final List<PassageId> shownPassageIds;
  final List<PassageId> lastTurnPassageIds;
  final List<String> shownCardIds;
  final PassageId? continuationPivotPassageId;
}

final class GuidanceIdle extends GuidanceState {
  const GuidanceIdle() : super();
}

/// Emitted after reopening a saved chat session so UI preserves restored turns
/// (unlike [GuidanceIdle], which resets visible chat history).
final class GuidanceRestored extends GuidanceState {
  const GuidanceRestored({
    required super.anchorThemeCodes,
    required super.turnCount,
    super.anchorUserText,
    super.shownPassageIds = const <PassageId>[],
    super.lastTurnPassageIds = const <PassageId>[],
    super.shownCardIds = const <String>[],
    super.continuationPivotPassageId,
  });
}

final class GuidanceProcessing extends GuidanceState {
  const GuidanceProcessing({
    required super.anchorThemeCodes,
    required super.turnCount,
    super.anchorUserText,
    super.shownPassageIds = const <PassageId>[],
    super.lastTurnPassageIds = const <PassageId>[],
    super.shownCardIds = const <String>[],
    super.continuationPivotPassageId,
    this.streamingReply = '',
  });

  /// Transient live reply preview emitted during SSE streaming.
  /// Discarded upon [GuidanceAnswered] and never forwarded as AI context.
  final String streamingReply;
}

final class GuidanceAnswered extends GuidanceState {
  const GuidanceAnswered({
    required this.answer,
    required super.anchorThemeCodes,
    required super.turnCount,
    super.anchorUserText,
    super.shownPassageIds = const <PassageId>[],
    super.lastTurnPassageIds = const <PassageId>[],
    super.shownCardIds = const <String>[],
    super.continuationPivotPassageId,
  });

  final GroundedAnswer answer;
}

final class GuidanceError extends GuidanceState {
  const GuidanceError({
    required this.message,
    required super.anchorThemeCodes,
    required super.turnCount,
    super.anchorUserText,
    super.shownPassageIds = const <PassageId>[],
    super.lastTurnPassageIds = const <PassageId>[],
    super.shownCardIds = const <String>[],
    super.continuationPivotPassageId,
  });

  final String message;
}
