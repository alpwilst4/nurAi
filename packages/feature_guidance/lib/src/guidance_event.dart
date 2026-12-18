import 'package:core_domain/core_domain.dart';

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
  });

  final String followUpText;
  final DeviceRuntimeStatus deviceStatus;
}

final class GuidanceSessionCleared extends GuidanceEvent {
  const GuidanceSessionCleared();
}
