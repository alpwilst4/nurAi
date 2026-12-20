import 'dart:async';
import 'dart:math' as math;

import 'package:core_domain/core_domain.dart';
import 'package:feature_learning/feature_learning.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:learning_domain/learning_domain.dart';

import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';
import 'correct_answer_page.dart';
import 'session_summary_page.dart';
import 'wrong_answer_page.dart';

/// Full-screen distraction-free RLL quiz flow with ~550ms green/red option
/// animations + haptic feedback transitioning smoothly into dedicated
/// Correct/Wrong Answer Pages and Session Summary.
class LearningQuizPage extends StatefulWidget {
  const LearningQuizPage({
    super.key,
    required this.onOpenReader,
    required this.settingsController,
  });

  final void Function({
    required String workId,
    PassageId? initialPassageId,
  }) onOpenReader;
  final ReadingSettingsController settingsController;

  @override
  State<LearningQuizPage> createState() => _LearningQuizPageState();
}

class _LearningQuizPageState extends State<LearningQuizPage>
    with SingleTickerProviderStateMixin {
  Timer? _feedbackTimer;
  late final AnimationController _shakeController;
  QuizPhase? _lastAnimatedPhase;

  @override
  void initState() {
    super.initState();
    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 480),
    );
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _shakeController.dispose();
    super.dispose();
  }

  void _scheduleTransitionToResultPage(BuildContext context, QuizPhase phase) {
    if (_lastAnimatedPhase == phase) return;
    _lastAnimatedPhase = phase;
    _feedbackTimer?.cancel();

    if (phase == QuizPhase.animatingCorrect) {
      HapticFeedback.mediumImpact();
    } else if (phase == QuizPhase.animatingWrong) {
      HapticFeedback.heavyImpact();
      if (!MediaQuery.disableAnimationsOf(context)) {
        _shakeController.forward(from: 0.0);
      }
    }

    _feedbackTimer = Timer(const Duration(milliseconds: 550), () {
      if (!mounted) return;
      context.read<LearningBloc>().add(const LearningFeedbackAnimationCompleted());
    });
  }

  Future<void> _confirmExit() async {
    final session = context.read<LearningBloc>().state.activeSession;
    if (session == null || session.phase == QuizPhase.summary) {
      context.read<LearningBloc>().add(const LearningSessionClosed());
      Navigator.of(context).pop();
      return;
    }

    final shouldLeave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Oturumdan Çıkılsın mı?'),
        content: const Text(
          'Şimdiye kadar çözdüğün sorular kaydedildi; ancak günlük seri yalnızca oturum tamamlanınca artar.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Devam Et'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Çık'),
          ),
        ],
      ),
    );
    if (shouldLeave == true && mounted) {
      context.read<LearningBloc>().add(const LearningSessionClosed());
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<LearningBloc, LearningState>(
      listenWhen: (prev, curr) =>
          prev.activeSession?.phase != curr.activeSession?.phase,
      listener: (context, state) {
        final phase = state.activeSession?.phase;
        if (phase == QuizPhase.animatingCorrect ||
            phase == QuizPhase.animatingWrong) {
          _scheduleTransitionToResultPage(context, phase!);
        } else {
          _lastAnimatedPhase = null;
        }
      },
      builder: (context, state) {
        final session = state.activeSession;
        if (session == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Külliyat Öğren')),
            body: const Center(child: CircularProgressIndicator()),
          );
        }

        final isFeedbackPhase = session.phase == QuizPhase.correctAnswerPage ||
            session.phase == QuizPhase.wrongAnswerPage;

        final Widget body = switch (session.phase) {
          QuizPhase.correctAnswerPage => CorrectAnswerPage(
              key: const ValueKey<String>('correct_page'),
              outcome: session.lastOutcome!,
              isLastItem: session.isLastItem,
              onNext: () => context
                  .read<LearningBloc>()
                  .add(const LearningProceedToNextQuestion()),
              onOpenReader: widget.onOpenReader,
            ),
          QuizPhase.wrongAnswerPage => WrongAnswerPage(
              key: const ValueKey<String>('wrong_page'),
              outcome: session.lastOutcome!,
              isLastItem: session.isLastItem,
              onNext: () => context
                  .read<LearningBloc>()
                  .add(const LearningProceedToNextQuestion()),
              onOpenReader: widget.onOpenReader,
            ),
          QuizPhase.summary => SessionSummaryPage(
              key: const ValueKey<String>('summary_page'),
              summary: session.summary!,
              onDone: () {
                context.read<LearningBloc>().add(const LearningSessionClosed());
                Navigator.of(context).pop();
              },
              onStartExtraPractice: () {
                context.read<LearningBloc>().add(
                      const LearningSessionStarted(
                        mode: LearningSessionMode.freePractice,
                        targetCount: 5,
                      ),
                    );
              },
            ),
          QuizPhase.question ||
          QuizPhase.animatingCorrect ||
          QuizPhase.animatingWrong =>
            _QuestionStageView(
              key: ValueKey<String>(
                'q_${session.currentIndex}_${session.currentItem?.question.questionId}',
              ),
              session: session,
              settings: widget.settingsController.value,
              shakeAnimation: _shakeController,
              onSelectOption: (optionId) {
                context
                    .read<LearningBloc>()
                    .add(LearningOptionSelected(optionId));
              },
            ),
        };

        return PopScope(
          canPop: session.phase == QuizPhase.summary,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              _confirmExit();
            }
          },
          child: Scaffold(
            appBar: isFeedbackPhase || session.phase == QuizPhase.summary
                ? null
                : AppBar(
                    leading: IconButton(
                      key: const Key('quiz_close_button'),
                      tooltip: 'Kapat',
                      onPressed: _confirmExit,
                      icon: const Icon(Icons.close_rounded),
                    ),
                    title: Row(
                      children: <Widget>[
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: LinearProgressIndicator(
                              value: ((session.currentIndex + 1) /
                                      session.queue.length)
                                  .clamp(0.0, 1.0),
                              minHeight: 8,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          '${session.currentIndex + 1}/${session.queue.length}',
                          style: Theme.of(context)
                              .textTheme
                              .labelLarge
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
            body: SafeArea(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 280),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: body,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _QuestionStageView extends StatelessWidget {
  const _QuestionStageView({
    super.key,
    required this.session,
    required this.settings,
    required this.shakeAnimation,
    required this.onSelectOption,
  });

  final LearningSessionViewState session;
  final ReadingSettings settings;
  final Animation<double> shakeAnimation;
  final ValueChanged<String> onSelectOption;

  static const List<String> _optionLetters = <String>['A', 'B', 'C', 'D'];

  @override
  Widget build(BuildContext context) {
    final item = session.currentItem!;
    final q = item.question;
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final okColor = isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
    final errColor =
        isDark ? const Color(0xFFFF8A80) : const Color(0xFFB3261E);

    final isAnimating = session.phase == QuizPhase.animatingCorrect ||
        session.phase == QuizPhase.animatingWrong;

    return CalmContentFrame(
      child: SingleChildScrollView(
        key: const Key('quiz_list_view'),
        padding: layout.pagePadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              Chip(
                avatar: Icon(
                  _iconForTier(q.tier),
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                label: Text(
                  'Katman ${q.tier.levelNumber} · ${q.tier.displayTitleTr}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (item.isRetry)
                Chip(
                  backgroundColor: theme.colorScheme.secondaryContainer,
                  avatar: Icon(
                    Icons.replay_rounded,
                    size: 16,
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                  label: Text(
                    'RLL Tekrar',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          // Verbatim SHA-256 verified passage card
          Card(
            color: theme.colorScheme.surfaceContainerLow,
            child: Padding(
              padding: EdgeInsets.all(layout.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '${q.passage.workTitle} · ${q.passage.chapterPath}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 170),
                    child: SingleChildScrollView(
                      child: Text(
                        q.passage.originalText,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          height: 1.55,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            q.promptTr,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < q.options.length; i++) ...<Widget>[
            _OptionCard(
              key: Key('quiz_option_$i'),
              letter: _optionLetters[i],
              option: q.options[i],
              minHeight: settings.minTouchTarget,
              isSelected: session.selectedOptionId == q.options[i].id,
              isCorrectOption: q.options[i].id == q.correctOptionId,
              phase: session.phase,
              okColor: okColor,
              errColor: errColor,
              shakeAnimation: shakeAnimation,
              onTap: isAnimating ? null : () => onSelectOption(q.options[i].id),
            ),
            const SizedBox(height: 10),
          ],
          ],
        ),
      ),
    );
  }

  static IconData _iconForTier(QuestionTier tier) {
    return switch (tier) {
      QuestionTier.lexicalAnchor => Icons.menu_book_outlined,
      QuestionTier.themeContext => Icons.hub_outlined,
      QuestionTier.deepComprehension => Icons.psychology_outlined,
    };
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({
    super.key,
    required this.letter,
    required this.option,
    required this.minHeight,
    required this.isSelected,
    required this.isCorrectOption,
    required this.phase,
    required this.okColor,
    required this.errColor,
    required this.shakeAnimation,
    required this.onTap,
  });

  final String letter;
  final QuestionOption option;
  final double minHeight;
  final bool isSelected;
  final bool isCorrectOption;
  final QuizPhase phase;
  final Color okColor;
  final Color errColor;
  final Animation<double> shakeAnimation;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isAnimatingCorrect =
        phase == QuizPhase.animatingCorrect && isSelected;
    final isAnimatingWrong = phase == QuizPhase.animatingWrong && isSelected;
    final revealCorrectHint =
        phase == QuizPhase.animatingWrong && isCorrectOption && !isSelected;

    Color borderColor = theme.colorScheme.outlineVariant;
    Color bgColor = theme.cardTheme.color ?? theme.colorScheme.surface;
    double borderWidth = 1.2;
    Widget? trailing;

    if (isAnimatingCorrect) {
      borderColor = okColor;
      bgColor = okColor.withValues(alpha: 0.16);
      borderWidth = 2.2;
      trailing = Icon(Icons.check_circle_rounded, color: okColor, size: 22);
    } else if (isAnimatingWrong) {
      borderColor = errColor;
      bgColor = errColor.withValues(alpha: 0.16);
      borderWidth = 2.2;
      trailing = Icon(Icons.cancel_rounded, color: errColor, size: 22);
    } else if (revealCorrectHint) {
      borderColor = okColor;
      borderWidth = 2.0;
    }

    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      constraints: BoxConstraints(minHeight: minHeight),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: borderWidth),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isAnimatingCorrect
                        ? okColor
                        : (isAnimatingWrong
                            ? errColor
                            : theme.colorScheme.primaryContainer),
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    letter,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                      color: (isAnimatingCorrect || isAnimatingWrong)
                          ? Colors.white
                          : theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    option.textTr,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      height: 1.35,
                    ),
                  ),
                ),
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: 8),
                  trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (isAnimatingWrong) {
      return AnimatedBuilder(
        animation: shakeAnimation,
        builder: (context, child) {
          final dx = math.sin(shakeAnimation.value * math.pi * 4) *
              (1.0 - shakeAnimation.value) *
              9.0;
          return Transform.translate(offset: Offset(dx, 0), child: child);
        },
        child: card,
      );
    }

    if (isAnimatingCorrect) {
      return TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 1.0, end: 1.025),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutBack,
        builder: (context, scale, child) =>
            Transform.scale(scale: scale, child: child),
        child: card,
      );
    }

    return card;
  }
}
