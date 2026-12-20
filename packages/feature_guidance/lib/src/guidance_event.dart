import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

sealed class GuidanceEvent {
  const GuidanceEvent();
}

final class NarrativeSubmitted extends GuidanceEvent {
  const NarrativeSubmitted({
    required this.userText,
    required this.deviceStatus,
    this.speedProfile = ResponseSpeedProfile.medium,
  });

  final String userText;
  final DeviceRuntimeStatus deviceStatus;
  final ResponseSpeedProfile speedProfile;
}

final class FollowUpSubmitted extends GuidanceEvent {
  const FollowUpSubmitted({
    required this.followUpText,
    required this.deviceStatus,
    this.explicitIntent,
    this.speedProfile = ResponseSpeedProfile.medium,
  });

  final String followUpText;
  final DeviceRuntimeStatus deviceStatus;
  final FollowUpIntent? explicitIntent;
  final ResponseSpeedProfile speedProfile;
}

final class GuidanceSessionCleared extends GuidanceEvent {
  const GuidanceSessionCleared();
}

/// Restores ONLY safe Stateless Re-Grounding metadata when reopening a saved local chat.
/// Never carries previous AI prose into prompts.
final class GuidanceSessionRestored extends GuidanceEvent {
  const GuidanceSessionRestored({
    required this.anchorThemeCodes,
    required this.turnCount,
    this.anchorUserText,
    this.shownPassageIds = const <PassageId>[],
    this.shownCardIds = const <String>[],
    this.continuationPivotPassageId,
  });

  final List<String> anchorThemeCodes;
  final int turnCount;
  final String? anchorUserText;
  final List<PassageId> shownPassageIds;
  final List<String> shownCardIds;
  final PassageId? continuationPivotPassageId;
}
