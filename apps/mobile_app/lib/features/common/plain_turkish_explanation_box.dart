import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../services/passage_plain_turkish_explainer.dart';
import '../../theme/responsive_layout.dart';

/// Shared serene card showing a closed-world Plain Modern Turkish explanation of a
/// Risale-i Nur passage alongside clickable Ottoman vocabulary chips.
class PlainTurkishExplanationBox extends StatelessWidget {
  const PlainTurkishExplanationBox({
    super.key,
    required this.explanation,
    this.loading = false,
    this.showEmptyHint = false,
    this.onTapTerm,
  });

  final PlainTurkishExplanation? explanation;
  final bool loading;
  final bool showEmptyHint;
  final void Function(LexiconEntry entry)? onTapTerm;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final summary = explanation?.plainTurkishSummary;
    final terms = explanation?.lexiconTerms ?? const <LexiconEntry>[];

    if (!loading &&
        !showEmptyHint &&
        (summary == null || summary.isEmpty) &&
        terms.isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      key: explanation == null
          ? null
          : Key('plain_turkish_box_${explanation!.passageId.value}'),
      width: double.infinity,
      padding: EdgeInsets.all(layout.isExtraCompact ? 10 : 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.colorScheme.secondary.withValues(alpha: 0.28),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.translate_rounded,
                size: 16,
                color: theme.colorScheme.secondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Anlaşılır Türkçe Açıklama',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.secondary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (loading)
            Row(
              children: <Widget>[
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: theme.colorScheme.secondary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Günümüz Türkçesine sadeleştiriliyor...',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ),
              ],
            )
          else if (summary != null && summary.isNotEmpty)
            Text(
              summary,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.58),
            )
          else if (terms.isNotEmpty)
            Text(
              'Bu pasajdaki önemli kavramların günümüz Türkçesi karşılıkları:',
              style: theme.textTheme.bodySmall,
            )
          else if (showEmptyHint)
            Text(
              'Bu pasaj için ek sözlük kaydı bulunamadı. Cihaz içi AI modeli kurulu olduğunda günümüz Türkçesi özeti burada görünür.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          if (!loading && terms.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final chipLabelMaxWidth =
                    (constraints.maxWidth - 28).clamp(100.0, 420.0);
                return Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: terms.map((entry) {
                    return ActionChip(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      label: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: chipLabelMaxWidth),
                        child: Text(
                          '${entry.headword}: ${_shorten(entry.shortGloss, 38)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                      onPressed: () {
                        if (onTapTerm != null) {
                          onTapTerm!(entry);
                        } else {
                          _showGlossDialog(context, entry);
                        }
                      },
                    );
                  }).toList(growable: false),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  static String _shorten(String text, int maxChars) {
    final clean = text.trim();
    if (clean.length <= maxChars) return clean;
    return '${clean.substring(0, maxChars - 1).trimRight()}…';
  }

  static void _showGlossDialog(BuildContext context, LexiconEntry entry) {
    final theme = Theme.of(context);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '${entry.headword}${entry.ottomanScript != null ? '  ·  ${entry.ottomanScript}' : ''}',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            if (entry.rootOrigin != null && entry.rootOrigin!.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                'Köken: ${entry.rootOrigin}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              entry.shortGloss,
              style: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
            ),
            if (entry.contextualNote != null &&
                entry.contextualNote!.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                entry.contextualNote!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
