import 'package:feature_learning/feature_learning.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../theme/responsive_layout.dart';

/// Compact daily streak & quick-start card displayed on [HomePage].
class HomeStreakCard extends StatelessWidget {
  const HomeStreakCard({
    super.key,
    required this.onOpenLearningTab,
  });

  final VoidCallback onOpenLearningTab;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);

    return BlocBuilder<LearningBloc, LearningState>(
      builder: (context, state) {
        final streak = state.dashboard?.streak;
        final currentStreak = streak?.currentStreak ?? 0;
        final completedToday = streak?.completedToday ?? false;

        return Card(
          color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.45),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onOpenLearningTab,
            child: Padding(
              padding: EdgeInsets.all(layout.cardPadding),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.local_fire_department_rounded,
                      color: currentStreak > 0
                          ? theme.colorScheme.secondary
                          : theme.colorScheme.outline,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          currentStreak > 0
                              ? '$currentStreak Günlük Seri'
                              : 'Günlük Külliyat Oyunu',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          completedToday
                              ? 'Bugünkü 5 soru tamamlandı ✓'
                              : '5 soruluk RLL dersiyle öğrenmeye başla',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    key: const Key('home_open_learning_button'),
                    style: layout.isExtraCompact
                        ? FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          )
                        : null,
                    onPressed: onOpenLearningTab,
                    child: Text(completedToday ? 'Pratik' : 'Başla'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
