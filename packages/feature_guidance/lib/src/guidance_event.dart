import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

sealed class GuidanceEvent {
  const GuidanceEvent();
}

final class NarrativeSubmitted extends GuidanceEvent {
  const NarrativeSubmitted({
    required this.userText,
    required this.deviceStatus,
  });

  final String userText;
  final DeviceRuntimeStatus deviceStatus;
}

final class FollowUpSubmitted extends GuidanceEvent {
  const FollowUpSubmitted({
    required this.followUpText,
    required this.deviceStatus,
    this.explicitIntent,
  });

  final String followUpText;
  final DeviceRuntimeStatus deviceStatus;
  final FollowUpIntent? explicitIntent;
}

final class GuidanceSessionCleared extends GuidanceEvent {
  const GuidanceSessionCleared();
}
