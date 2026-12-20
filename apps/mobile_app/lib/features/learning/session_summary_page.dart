// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:learning_domain/learning_domain.dart';

import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';

class SessionSummaryPage extends StatelessWidget {
  const SessionSummaryPage({
    super.key,
    required this.summary,
    required this.onDone,
    required this.onStartExtraPractice,
  });

  final SessionSummary summary;
  final VoidCallback onDone;
  final VoidCallback onStartExtraPractice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final accuracyPct = (summary.accuracyRatio * 100).round();

    return CalmContentFrame(
      child: ListView(
        padding: layout.pagePadding,
        children: <Widget>[
          const SizedBox(height: 18),
          Center(
            child: Container(
              width: 86,
              height: 86,
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                summary.dailyGoalJustCompleted
                    ? Icons.local_fire_department_rounded
                    : Icons.emoji_events_rounded,
                size: 46,
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            summary.dailyGoalJustCompleted
                ? 'Günlük Seri Devam Ediyor!'
                : 'Oturum Tamamlandı!',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 16),
          if (summary.mode == LearningSessionMode.dailyRll) ...<Widget>[
            Card(
              color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.75),
              child: Padding(
                padding: EdgeInsets.all(layout.cardPadding),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.local_fire_department_rounded,
                      color: theme.colorScheme.secondary,
                      size: 32,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '${summary.streakAfter} Günlük Seri',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            summary.notificationsDeferredToTomorrow
                                ? 'Bugünün kalan hatırlatma bildirimleri kapatıldı; yarın devam edecek.'
                                : 'Bugünkü 5 soruluk RLL dersin başarıyla kaydedildi.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],
          Card(
            child: Padding(
              padding: EdgeInsets.all(layout.cardPadding),
              child: Row(
                children: <Widget>[
                  _SummaryStat(
                    label: 'Doğruluk',
                    value: '%$accuracyPct',
                  ),
                  _SummaryStat(
                    label: 'İlk Doğru',
                    value:
                        '${summary.firstTryCorrectCount}/${summary.baseQuestionCount}',
                  ),
                  _SummaryStat(
                    label: 'RLL Telafi',
                    value: '${summary.recoveredMistakesCount}',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            key: const Key('summary_done_button'),
            onPressed: onDone,
            icon: const Icon(Icons.check_rounded),
            label: const Text('Öğren Ekranına Dön'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const Key('summary_extra_practice_button'),
            onPressed: onStartExtraPractice,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Ekstra Pratik Yap'),
          ),
        ],
      ),
    );
  }
}

class _SummaryStat extends StatelessWidget {
  const _SummaryStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        children: <Widget>[
          Text(
            value,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }
}
