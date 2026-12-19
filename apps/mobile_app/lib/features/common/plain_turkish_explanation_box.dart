import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../services/passage_plain_turkish_explainer.dart';
import '../../theme/responsive_layout.dart';

/// Shared serene card showing a deep, closed-world Plain Modern Turkish explanation of a
/// Risale-i Nur passage alongside key points, daily reflection, and clickable vocabulary chips.
class PlainTurkishExplanationBox extends StatelessWidget {
  const PlainTurkishExplanationBox({
    super.key,
    required this.explanation,
    this.loading = false,
    this.showEmptyHint = false,
    this.onTapTerm,
    this.onRefresh,
  });

  final PlainTurkishExplanation? explanation;
  final bool loading;
  final bool showEmptyHint;
  final void Function(LexiconEntry entry)? onTapTerm;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final summary = explanation?.plainTurkishSummary;
    final keyPoints = explanation?.keyPoints ?? const <String>[];
    final reflection = explanation?.dailyReflection;
    final terms = explanation?.lexiconTerms ?? const <LexiconEntry>[];
    final extraGlossary =
        explanation?.extraGlossary ?? const <PlainGlossaryItem>[];
    final hasAnyGlossary = terms.isNotEmpty || extraGlossary.isNotEmpty;

    final hasBody = (summary != null && summary.trim().isNotEmpty) ||
        keyPoints.isNotEmpty ||
        (reflection != null && reflection.trim().isNotEmpty) ||
        hasAnyGlossary;

    if (!loading && !showEmptyHint && !hasBody) {
      return const SizedBox.shrink();
    }

    final paragraphs = (summary != null && summary.trim().isNotEmpty)
        ? summary
            .trim()
            .split(RegExp(r'\n\s*\n'))
            .map((p) => p.trim())
            .where((p) => p.isNotEmpty)
            .toList(growable: false)
        : const <String>[];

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
              if (!loading && onRefresh != null)
                IconButton(
                  tooltip: 'Açıklamayı Yenile',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 30, minHeight: 30),
                  padding: EdgeInsets.zero,
                  onPressed: onRefresh,
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 17,
                    color: theme.colorScheme.secondary,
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
                    'Pasaj derinlemesine günümüz Türkçesine açılıyor...',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ),
              ],
            )
          else if (paragraphs.isNotEmpty) ...<Widget>[
            for (var i = 0; i < paragraphs.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(height: 10),
              Text(
                paragraphs[i],
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.62),
              ),
            ],
          ] else if (hasAnyGlossary)
            Text(
              'Bu pasajdaki önemli kavramların günümüz Türkçesi karşılıkları:',
              style: theme.textTheme.bodySmall,
            )
          else if (showEmptyHint)
            Text(
              'Bu pasaj için ek sözlük kaydı bulunamadı. Cihaz içi AI modeli veya bulut bağlantısı hazır olduğunda derinlemesine açıklama burada görünür.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          if (!loading && keyPoints.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Text(
              'Öne Çıkan Noktalar',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.secondary,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            for (final point in keyPoints)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.secondary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        point,
                        style:
                            theme.textTheme.bodySmall?.copyWith(height: 1.5),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (!loading &&
              reflection != null &&
              reflection.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(layout.isExtraCompact ? 10 : 12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: theme.colorScheme.secondary.withValues(alpha: 0.22),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Hayata Yansıması',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.secondary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    reflection.trim(),
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
                  ),
                ],
              ),
            ),
          ],
          if (!loading && hasAnyGlossary) ...<Widget>[
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final chipLabelMaxWidth =
                    (constraints.maxWidth - 28).clamp(100.0, 420.0);
                return Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final entry in terms)
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        label: ConstrainedBox(
                          constraints:
                              BoxConstraints(maxWidth: chipLabelMaxWidth),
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
                      ),
                    for (final item in extraGlossary)
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        label: ConstrainedBox(
                          constraints:
                              BoxConstraints(maxWidth: chipLabelMaxWidth),
                          child: Text(
                            '${item.term}: ${_shorten(item.meaning, 38)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall,
                          ),
                        ),
                        onPressed: () {
                          final synthetic = LexiconEntry(
                            entryId: 'ai-${item.term}',
                            headword: item.term,
                            shortGloss: item.meaning,
                            sourceLicense: 'passage-context',
                          );
                          if (onTapTerm != null) {
                            onTapTerm!(synthetic);
                          } else {
                            _showGlossDialog(context, synthetic);
                          }
                        },
                      ),
                  ],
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
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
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
              if (entry.rootOrigin != null &&
                  entry.rootOrigin!.isNotEmpty) ...<Widget>[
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
      ),
    );
  }
}
