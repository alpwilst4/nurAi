import 'package:learning_domain/learning_domain.dart';

sealed class LearningEvent {
  const LearningEvent();
}

final class LearningDashboardRequested extends LearningEvent {
  const LearningDashboardRequested();
}

final class LearningSessionStarted extends LearningEvent {
  const LearningSessionStarted({
    required this.mode,
    this.workIdFilter,
    this.themeCodeFilter,
    this.targetCount = 5,
  });

  final LearningSessionMode mode;
  final String? workIdFilter;
  final String? themeCodeFilter;
  final int targetCount;
}

final class LearningOptionSelected extends LearningEvent {
  const LearningOptionSelected(this.optionId);

  final String optionId;
}

final class LearningFeedbackAnimationCompleted extends LearningEvent {
  const LearningFeedbackAnimationCompleted();
}

final class LearningProceedToNextQuestion extends LearningEvent {
  const LearningProceedToNextQuestion();
}

final class LearningSessionClosed extends LearningEvent {
  const LearningSessionClosed();
}

final class LearningNotificationSettingsUpdated extends LearningEvent {
  const LearningNotificationSettingsUpdated(
    this.settings, {
    this.requestOsPermission = true,
  });

  final NotificationScheduleSettings settings;
  final bool requestOsPermission;
}
