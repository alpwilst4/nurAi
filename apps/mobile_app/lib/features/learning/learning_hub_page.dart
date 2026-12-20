import 'package:core_domain/core_domain.dart';
import 'package:feature_learning/feature_learning.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:learning_domain/learning_domain.dart';

import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';
import 'learning_notification_sheet.dart';
import 'learning_quiz_page.dart';

/// 5th bottom navigation tab ("Öğren"): displays streak hero card, 7-day
/// calendar strip, Daily 5-Question RLL CTA, 3-tier spiral mastery, and
/// work-filtered free practice chips.
class LearningHubPage extends StatefulWidget {
  const LearningHubPage({
    super.key,
    required this.settingsController,
    required this.onOpenReader,
  });

  final ReadingSettingsController settingsController;
  final void Function({
    required String workId,
    PassageId? initialPassageId,
  }) onOpenReader;

  @override
  State<LearningHubPage> createState() => _LearningHubPageState();
}

class _LearningHubPageState extends State<LearningHubPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bloc = context.read<LearningBloc>();
      if (bloc.state.dashboard == null && !bloc.state.isLoadingDashboard) {
        bloc.add(const LearningDashboardRequested());
      }
    });
  }

  Future<void> _launchSession({
    required LearningSessionMode mode,
    String? workIdFilter,
  }) async {
    final bloc = context.read<LearningBloc>();
    bloc.add(
      LearningSessionStarted(
        mode: mode,
        workIdFilter: workIdFilter,
        targetCount: 5,
      ),
    );
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => BlocProvider<LearningBloc>.value(
          value: bloc,
          child: LearningQuizPage(
            onOpenReader: widget.onOpenReader,
            settingsController: widget.settingsController,
          ),
        ),
      ),
    );
    if (mounted && bloc.state.activeSession != null) {
      bloc.add(const LearningDashboardRequested());
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);

    return BlocBuilder<LearningBloc, LearningState>(
      builder: (context, state) {
        final dash = state.dashboard;

        return CalmContentFrame(
          child: ListView(
            padding: layout.pagePadding,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.school_rounded,
                      color: theme.colorScheme.primary,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Külliyat Öğren',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        Text(
                          'Özyinelemeli Öğrenme (RLL) · %100 Çevrimdışı',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton.filledTonal(
                    key: const Key('learning_notification_button'),
                    tooltip: 'Bildirim Ayarları',
                    onPressed: dash == null
                        ? null
                        : () => showLearningNotificationSheet(
                              context: context,
                              initialSettings: dash.notificationSettings,
                              onSave: (next) {
                                context.read<LearningBloc>().add(
                                      LearningNotificationSettingsUpdated(next),
                                    );
                              },
                            ),
                    icon: Icon(
                      (dash?.notificationSettings.masterEnabled ?? true)
                          ? Icons.notifications_active_outlined
                          : Icons.notifications_off_outlined,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (state.isLoadingDashboard && dash == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (dash != null) ...<Widget>[
                // 1. Streak Hero Card + 7-day strip
                Card(
                  color: theme.colorScheme.secondaryContainer
                      .withValues(alpha: 0.55),
                  child: Padding(
                    padding: EdgeInsets.all(layout.cardPadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(
                              Icons.local_fire_department_rounded,
                              size: 36,
                              color: dash.streak.currentStreak > 0
                                  ? theme.colorScheme.secondary
                                  : theme.colorScheme.outline,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    '${dash.streak.currentStreak} Günlük Seri',
                                    key: const Key('learning_streak_count_text'),
                                    style: theme.textTheme.headlineSmall
                                        ?.copyWith(
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  Text(
                                    dash.streak.completedToday
                                        ? 'Bugünkü ders tamamlandı ✓ · En uzun: ${dash.streak.bestStreak} gün'
                                        : 'Bugün 5 soru çöz · En uzun: ${dash.streak.bestStreak} gün',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color:
                                          theme.colorScheme.onSecondaryContainer,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        _SevenDayStreakStrip(days: dash.streak.recentDays),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // 2. Daily 5-Question RLL Lesson CTA
                Card(
                  child: Padding(
                    padding: EdgeInsets.all(layout.cardPadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(
                              Icons.auto_awesome_rounded,
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                dash.streak.completedToday
                                    ? 'GÜNÜN DERSİ TAMAMLANDI'
                                    : 'GÜNÜN 5 SORULUK DERSİ',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.9,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          dash.dueCount > 0
                              ? '${dash.dueCount} tekrar bekleyen soru · ${dash.totalPoolCount} soruluk havuz'
                              : '${dash.totalPoolCount} soruluk çevrimdışı RLL havuzu hazır',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            key: const Key('learning_start_daily_button'),
                            onPressed: state.isStartingSession
                                ? null
                                : () => _launchSession(
                                      mode: dash.streak.completedToday
                                          ? LearningSessionMode.freePractice
                                          : LearningSessionMode.dailyRll,
                                    ),
                            icon: Icon(
                              dash.streak.completedToday
                                  ? Icons.replay_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                            label: Text(
                              dash.streak.completedToday
                                  ? 'Ekstra Pratik Başlat (5 Soru)'
                                  : 'Günlük Derse Başla (5 Soru)',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // 3. RLL 3-Tier Spiral Mastery Card
                Card(
                  child: Padding(
                    padding: EdgeInsets.all(layout.cardPadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'RLL Sarmal Ustalık',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 12),
                        _TierProgressRow(
                          label: 'Katman 1 · Kavram & Lügat',
                          mastered: dash.tierSummary.tier1Mastered,
                          total: dash.tierSummary.tier1Total,
                        ),
                        const SizedBox(height: 10),
                        _TierProgressRow(
                          label: 'Katman 2 · Tema & Bağlam',
                          mastered: dash.tierSummary.tier2Mastered,
                          total: dash.tierSummary.tier2Total,
                        ),
                        const SizedBox(height: 10),
                        _TierProgressRow(
                          label: 'Katman 3 · Derin Anlam',
                          mastered: dash.tierSummary.tier3Mastered,
                          total: dash.tierSummary.tier3Total,
                        ),
                        if (dash.tierSummary.conceptsInRemediation > 0) ...<Widget>[
                          const SizedBox(height: 12),
                          Text(
                            '${dash.tierSummary.conceptsInRemediation} kavram için temel pekiştirme soruları öne çekildi.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.secondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // 4. Free Practice & Work Filter Chips
                Card(
                  child: Padding(
                    padding: EdgeInsets.all(layout.cardPadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Serbest Pratik ve Eser Seçimi',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            ActionChip(
                              key: const Key('learning_practice_all_chip'),
                              avatar:
                                  const Icon(Icons.library_books_outlined, size: 16),
                              label: const Text('Tüm Külliyat'),
                              onPressed: () => _launchSession(
                                mode: LearningSessionMode.freePractice,
                              ),
                            ),
                            ActionChip(
                              key: const Key('learning_practice_mistakes_chip'),
                              avatar: const Icon(Icons.replay_rounded, size: 16),
                              label: Text(
                                dash.strugglingCount > 0
                                    ? 'Zorlandıklarım (${dash.strugglingCount})'
                                    : 'Zorlandıklarım',
                              ),
                              onPressed: () => _launchSession(
                                mode: LearningSessionMode.reviewMistakes,
                              ),
                            ),
                            for (final work in dash.availableWorks.take(8))
                              ActionChip(
                                avatar: const Icon(Icons.menu_book_outlined,
                                    size: 16),
                                label: Text(work.canonicalTitle),
                                onPressed: () => _launchSession(
                                  mode: LearningSessionMode.freePractice,
                                  workIdFilter: work.workId,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (state.errorMessage != null) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  state.errorMessage!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _SevenDayStreakStrip extends StatelessWidget {
  const _SevenDayStreakStrip({required this.days});

  final List<DailyActivityRecord> days;

  static const List<String> _weekdayShorts = <String>[
    'Pzt',
    'Sal',
    'Çar',
    'Per',
    'Cum',
    'Cmt',
    'Paz',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: <Widget>[
        for (var i = 0; i < days.length; i++)
          _DayDot(
            label: _labelForDate(days[i].localDate),
            done: days[i].dailySessionCompleted,
            isToday: i == days.length - 1,
            theme: theme,
          ),
      ],
    );
  }

  static String _labelForDate(String isoDate) {
    final parsed = DateTime.tryParse(isoDate);
    if (parsed == null) return '·';
    return _weekdayShorts[(parsed.weekday - 1).clamp(0, 6)];
  }
}

class _DayDot extends StatelessWidget {
  const _DayDot({
    required this.label,
    required this.done,
    required this.isToday,
    required this.theme,
  });

  final String label;
  final bool done;
  final bool isToday;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: done
                ? theme.colorScheme.primary
                : theme.colorScheme.surface.withValues(alpha: 0.7),
            border: Border.all(
              color: isToday
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outlineVariant,
              width: isToday ? 2 : 1,
            ),
          ),
          child: done
              ? Icon(Icons.check_rounded,
                  size: 16, color: theme.colorScheme.onPrimary)
              : null,
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _TierProgressRow extends StatelessWidget {
  const _TierProgressRow({
    required this.label,
    required this.mastered,
    required this.total,
  });

  final String label;
  final int mastered;
  final int total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ratio = total == 0 ? 0.0 : (mastered / total).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              '$mastered/$total',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: ratio,
            minHeight: 7,
          ),
        ),
      ],
    );
  }
}
