import 'dart:math' as math;

import 'package:core_domain/core_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:learning_domain/learning_domain.dart';

import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';

/// Dedicated full-screen Correct Answer feedback page with a subtle emerald
/// burst animation, RLL spacing info, grounded explanation, and lexicon badges.
class CorrectAnswerPage extends StatefulWidget {
  const CorrectAnswerPage({
    super.key,
    required this.outcome,
    required this.isLastItem,
    required this.onNext,
    required this.onOpenReader,
  });

  final AnswerOutcome outcome;
  final bool isLastItem;
  final VoidCallback onNext;
  final void Function({
    required String workId,
    PassageId? initialPassageId,
  }) onOpenReader;

  @override
  State<CorrectAnswerPage> createState() => _CorrectAnswerPageState();
}

class _CorrectAnswerPageState extends State<CorrectAnswerPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
    } else if (!_controller.isAnimating && _controller.value == 0.0) {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final q = widget.outcome.question;
    final isDark = theme.brightness == Brightness.dark;
    final successColor =
        isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
    final successBg =
        isDark ? const Color(0xFF0E2B1A) : const Color(0xFFECFDF3);

    return Container(
      color: successBg,
      child: CalmContentFrame(
        child: Column(
          children: <Widget>[
            Expanded(
              child: SingleChildScrollView(
                key: const Key('correct_list_view'),
                padding: layout.pagePadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
            const SizedBox(height: 12),
            Center(
              child: SizedBox(
                width: 140,
                height: 140,
                child: AnimatedBuilder(
                  animation: _controller,
                  builder: (context, child) {
                    final progress = Curves.easeOutBack
                        .transform(_controller.value.clamp(0.0, 1.0));
                    return CustomPaint(
                      painter: _EmeraldBurstPainter(
                        progress: _controller.value,
                        color: successColor,
                      ),
                      child: Center(
                        child: Transform.scale(
                          scale: 0.65 + (0.35 * progress.clamp(0.0, 1.2)),
                          child: child,
                        ),
                      ),
                    );
                  },
                  child: Container(
                    width: 82,
                    height: 82,
                    decoration: BoxDecoration(
                      color: successColor,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.check_rounded,
                      color: isDark ? const Color(0xFF052E16) : Colors.white,
                      size: 46,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Doğru Bildin!',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
                color: successColor,
              ),
            ),
            const SizedBox(height: 10),
            Center(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  Chip(
                    avatar: Icon(Icons.schedule_rounded,
                        size: 16, color: successColor),
                    label: Text(
                      'RLL: ${widget.outcome.nextReviewInDays} gün sonra tekrar',
                    ),
                  ),
                  Chip(
                    avatar: Icon(Icons.layers_outlined,
                        size: 16, color: successColor),
                    label: Text(
                      'Ustalık: ${widget.outcome.updatedProgress.masteryLevel}/5',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Card(
              child: Padding(
                padding: EdgeInsets.all(layout.cardPadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Icon(Icons.verified_rounded,
                            size: 18, color: successColor),
                        const SizedBox(width: 6),
                        Text(
                          'Doğru Cevap',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: successColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      q.correctOption.textTr,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Divider(height: 24),
                    Text(
                      'Kısa İzah',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      q.explanationTr,
                      style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '${q.passage.workTitle} · ${q.passage.chapterPath}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (q.passageLexiconTerms.isNotEmpty) ...<Widget>[
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: EdgeInsets.all(layout.cardPadding),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Pasajdaki Kavramlar',
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final term in q.passageLexiconTerms.take(4))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text.rich(
                            TextSpan(
                              children: <InlineSpan>[
                                TextSpan(
                                  text: '${term.headword}: ',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700),
                                ),
                                TextSpan(text: term.shortGloss),
                              ],
                            ),
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
            Container(
              decoration: BoxDecoration(
                color: successBg,
                border: Border(
                  top: BorderSide(
                    color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
              ),
              padding: EdgeInsets.symmetric(
                horizontal: layout.pagePadding.horizontal / 2,
                vertical: 12,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('correct_page_read_button'),
                      onPressed: () => widget.onOpenReader(
                        workId: q.passage.workId,
                        initialPassageId: q.passage.id,
                      ),
                      icon: const Icon(Icons.menu_book_rounded, size: 18),
                      label: const Text(
                        'Külliyatta Oku',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('correct_page_next_button'),
                      style: FilledButton.styleFrom(
                        backgroundColor: successColor,
                        foregroundColor:
                            isDark ? const Color(0xFF052E16) : Colors.white,
                      ),
                      onPressed: widget.onNext,
                      icon: Icon(
                        widget.isLastItem
                            ? Icons.flag_rounded
                            : Icons.arrow_forward_rounded,
                        size: 18,
                      ),
                      label: Text(
                        widget.isLastItem ? 'Oturumu Bitir' : 'Sonraki Soru',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmeraldBurstPainter extends CustomPainter {
  const _EmeraldBurstPainter({
    required this.progress,
    required this.color,
  });

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final fade = (1.0 - (progress * 0.85)).clamp(0.0, 1.0);
    final ringPaint = Paint()
      ..color = color.withValues(alpha: fade * 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0;
    canvas.drawCircle(center, 36 + (progress * 32), ringPaint);

    final rayPaint = Paint()
      ..color = color.withValues(alpha: fade * 0.75)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 3.2;

    const rayCount = 10;
    for (var i = 0; i < rayCount; i++) {
      final angle = (math.pi * 2 / rayCount) * i - math.pi / 2;
      final r1 = 44 + (progress * 12);
      final r2 = 52 + (progress * 18);
      canvas.drawLine(
        center + Offset(math.cos(angle) * r1, math.sin(angle) * r1),
        center + Offset(math.cos(angle) * r2, math.sin(angle) * r2),
        rayPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _EmeraldBurstPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}
