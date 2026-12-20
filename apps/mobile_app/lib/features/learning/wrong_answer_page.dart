import 'package:core_domain/core_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:learning_domain/learning_domain.dart';

import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';

/// Dedicated full-screen Wrong Answer feedback page showing selected vs.
/// correct option, passage-grounded explanation, Ottoman glossary badges,
/// and RLL intra-session / spiral remediation coaching.
class WrongAnswerPage extends StatelessWidget {
  const WrongAnswerPage({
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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final q = outcome.question;
    final isDark = theme.brightness == Brightness.dark;

    final errColor =
        isDark ? const Color(0xFFFF8A80) : const Color(0xFFB3261E);
    final errBg = isDark ? const Color(0xFF2B1211) : const Color(0xFFFEF2F2);
    final okColor = isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);

    return Container(
      color: errBg,
      child: CalmContentFrame(
        child: Column(
          children: <Widget>[
            Expanded(
              child: SingleChildScrollView(
                key: const Key('wrong_list_view'),
                padding: layout.pagePadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
            const SizedBox(height: 16),
            Center(
              child: Container(
                width: 78,
                height: 78,
                decoration: BoxDecoration(
                  color: errColor,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.close_rounded,
                  color: isDark ? const Color(0xFF330606) : Colors.white,
                  size: 44,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Doğrusunu İnceleyelim',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
                color: errColor,
              ),
            ),
            const SizedBox(height: 16),
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: errColor.withValues(alpha: 0.65), width: 1.5),
              ),
              child: Padding(
                padding: EdgeInsets.all(layout.cardPadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Senin Seçimin',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: errColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      outcome.selectedOption.textTr,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: okColor, width: 2),
              ),
              child: Padding(
                padding: EdgeInsets.all(layout.cardPadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Icon(Icons.check_circle_rounded,
                            size: 18, color: okColor),
                        const SizedBox(width: 6),
                        Text(
                          'Doğru Cevap',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: okColor,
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
                      'Pasaja Dayalı İzah',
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
            const SizedBox(height: 12),
            Card(
              color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.7),
              child: Padding(
                padding: EdgeInsets.all(layout.cardPadding),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.replay_rounded,
                      color: theme.colorScheme.secondary,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'RLL Tekrar Planı',
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: theme.colorScheme.onSecondaryContainer,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            outcome.scheduledIntraSessionRetry
                                ? 'Bu soruyu bu oturum içinde birkaç soru sonra ve yarın tekrar soracağız.'
                                : 'Bu soruyu pekiştirme için yarın yeniden soracağız.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                          ),
                          if (outcome.triggeredSpiralRemediation) ...<Widget>[
                            const SizedBox(height: 4),
                            Text(
                              'Özyinelemeli öğrenme: Bu kavramın temel lügat ve tema soruları bir sonraki seçimde öne çekildi.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSecondaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (q.passageLexiconTerms.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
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
                color: errBg,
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
                      key: const Key('wrong_page_read_button'),
                      onPressed: () => onOpenReader(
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
                      key: const Key('wrong_page_next_button'),
                      onPressed: onNext,
                      icon: Icon(
                        isLastItem
                            ? Icons.flag_rounded
                            : Icons.arrow_forward_rounded,
                        size: 18,
                      ),
                      label: Text(
                        isLastItem ? 'Oturumu Bitir' : 'Anladım, Devam Et',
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
