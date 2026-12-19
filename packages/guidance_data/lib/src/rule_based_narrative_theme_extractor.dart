import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

/// Deterministic, zero-RAM narrative theme extractor mapping everyday Turkish stories
/// onto closed SituationTheme codes without requiring an LLM.
final class RuleBasedNarrativeThemeExtractor
    implements NarrativeThemeExtractorPort {
  const RuleBasedNarrativeThemeExtractor({
    TurkishTextNormalizer? normalizer,
  }) : _normalizer = normalizer ?? const TurkishTextNormalizer();

  final TurkishTextNormalizer _normalizer;

  @override
  Future<List<String>> extractThemeCodes({
    required String userText,
    required List<SituationTheme> availableThemes,
  }) async {
    final normalizedText = _normalizer.normalize(userText);
    final stemmedTokens = _normalizer.tokenizeWithStems(userText);
    final scores = <String, int>{};

    for (final theme in availableThemes) {
      var hitCount = 0;
      for (final keyword in theme.triggerKeywordsNormalized) {
        if (_normalizer.matchesNormalizedKeyword(
          normalizedText: normalizedText,
          stemmedTokens: stemmedTokens,
          normalizedKeyword: keyword,
        )) {
          hitCount++;
        }
      }
      if (hitCount > 0) {
        scores[theme.themeCode] = hitCount;
      }
    }

    final ranked = scores.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });

    return ranked.take(3).map((e) => e.key).toList(growable: false);
  }
}
