import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';

/// Term/meaning pair generated strictly from the target passage to complement
/// offline dictionary glosses.
final class PlainGlossaryItem {
  const PlainGlossaryItem({
    required this.term,
    required this.meaning,
  });

  final String term;
  final String meaning;
}

/// Result of explaining a single verbatim Risale-i Nur passage in deep, clear modern Turkish,
/// paired with structured insights, passage-grounded reflection, and vocabulary glosses.
final class PlainTurkishExplanation {
  const PlainTurkishExplanation({
    required this.passageId,
    required this.lexiconTerms,
    this.plainTurkishSummary,
    this.keyPoints = const <String>[],
    this.dailyReflection,
    this.extraGlossary = const <PlainGlossaryItem>[],
    this.isFromLocalAi = false,
  });

  final PassageId passageId;
  final List<LexiconEntry> lexiconTerms;
  final String? plainTurkishSummary;
  final List<String> keyPoints;
  final String? dailyReflection;
  final List<PlainGlossaryItem> extraGlossary;
  final bool isFromLocalAi;

  bool get hasAnyContent =>
      (plainTurkishSummary != null && plainTurkishSummary!.trim().isNotEmpty) ||
      keyPoints.isNotEmpty ||
      (dailyReflection != null && dailyReflection!.trim().isNotEmpty) ||
      lexiconTerms.isNotEmpty ||
      extraGlossary.isNotEmpty;
}

/// Produces a deep, closed-world modern Turkish explanation + structured key points +
/// grounded daily reflection + interactive Ottoman word glosses strictly anchored to a
/// single verified [Passage], never mutating original text.
final class PassagePlainTurkishExplainer {
  PassagePlainTurkishExplainer({
    required LocalInferenceEnginePort inferenceEngine,
    required LexiconLookupPort lexiconPort,
    ClosedWorldEntailmentGate? entailmentGate,
  })  : _engine = inferenceEngine,
        _lexiconPort = lexiconPort,
        _gate = entailmentGate ?? const ClosedWorldEntailmentGate();

  final LocalInferenceEnginePort _engine;
  final LexiconLookupPort _lexiconPort;
  final ClosedWorldEntailmentGate _gate;

  final Map<String, PlainTurkishExplanation> _cache =
      <String, PlainTurkishExplanation>{};
  final Map<String, Future<PlainTurkishExplanation>> _inFlight =
      <String, Future<PlainTurkishExplanation>>{};

  static const int _maxPassageChars = 2600;

  static const String _conversationalSystemPrompt =
      'Sen verilen Risale-i Nur pasajını günümüzün çok sade, akıcı, derinlikli ve sıcak '
      'Türkçesiyle hiçbir temsil (benzetme), mantık adımı, Arapça ifade veya ince anlam '
      'kaybı olmadan açan kapalı-dünya bir şerh yardımcısısın. '
      'Kısa ve yüzeysel 1-2 cümlelik özet yazma. '
      'Asla pasaj dışından psikoloji, terapi, mindfulness, başka kitap, dış filozof veya kişisel fetva ekleme. '
      'Yalnızca şu geçerli JSON nesnesini döndür (markdown çiti veya ekstra açıklama yazma): '
      '{"plain_turkish":"Pasajın tamamını sade ve akıcı bir dille açan, \\n\\n ile ayrılmış 2-3 doyurucu paragraf",'
      '"key_points":["Pasajdaki temel hikmet, temsil veya sebep-sonuç vurgularını anlatan 2-4 net madde"],'
      '"daily_reflection":"Yalnızca bu pasajın bakış açısının günlük hayata ve iç dünyaya nasıl ışık tuttuğunu anlatan 1 sıcak paragraf",'
      '"word_glosses":[{"term":"Pasajdaki ağır Osmanlıca/Arapça kelime","meaning":"Sade Türkçe karşılığı"}]} '
      '(word_glosses en fazla 6 kelime içersin).';

  static const String _systemPrompt =
      'Sen yalnizca verilen Risale-i Nur pasajlarina dayanan kapali-dunya bir aciklama motorusun. '
      'Asla alinti metni uretme; yalnizca IZINLI_PASAJLAR icindeki passage_id kimliklerine atif yap. '
      'Kulliyat disindan psikoloji, terapi, kisisel gelisim, baska kitap veya kisisel fetva uretme. '
      'Pasajin tamamini, varsa temsil ve temel vurgularini atlamadan derinlemesine acikla. '
      'Yalnizca su gecerli JSON semasini dondur (ekstra metin veya markdown yazma): '
      '{"detected_theme_codes":["tema_kodu"],"claims":[{"claim_type":"passage_summary",'
      '"text":"derinlikli ve anlasilir Turkce aciklama","cited_passage_ids":["PASAJ_ID"],"contains_personal_verdict":false}],"abstain":false}.';

  static String _buildSinglePassageSummaryGbnf(PassageId passageId) {
    final escapedId = passageId.value
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"');
    return '''
root ::= "{" ws "\\"detected_theme_codes\\"" ws ":" ws "[]" "," ws "\\"claims\\"" ws ":" ws "[" ws claim ("," ws claim){0,2} ws "]" "," ws "\\"abstain\\"" ws ":" ws "false" ws "}"
claim ::= "{" ws "\\"claim_type\\"" ws ":" ws "\\"passage_summary\\"" "," ws "\\"text\\"" ws ":" ws safe-string "," ws "\\"cited_passage_ids\\"" ws ":" ws "[" ws "\\"$escapedId\\"" ws "]" "," ws "\\"contains_personal_verdict\\"" ws ":" ws "false" ws "}"
safe-string ::= "\\"" [^"\\\\\\n\\r]{20,900} "\\""
ws ::= [ \\t\\n]*
''';
  }

  PlainTurkishExplanation? peekCached(PassageId id) => _cache[id.value];

  /// Instant `< 2ms` path when a passage already has a verified per-passage modern Turkish
  /// summary from an elaboration/simplification turn: attaches offline Ottoman lexicon glosses
  /// without firing a redundant second local LLM call.
  Future<PlainTurkishExplanation> explainWithPrefilledSummary(
    Passage passage,
    String summary,
  ) async {
    final termsRes = await _lexiconPort.findTermsInText(
      passage.originalText,
      limit: 12,
    );
    final terms = termsRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <LexiconEntry>[],
    );
    final trimmed = summary.trim();
    final result = PlainTurkishExplanation(
      passageId: passage.id,
      lexiconTerms: terms,
      plainTurkishSummary: trimmed.isNotEmpty ? trimmed : null,
      isFromLocalAi: trimmed.isNotEmpty,
    );
    _cache[passage.id.value] = result;
    return result;
  }

  Future<PlainTurkishExplanation> explainPassage(
    Passage passage, {
    bool useLocalAi = true,
    bool forceRefresh = false,
  }) {
    if (!forceRefresh) {
      final existing = _cache[passage.id.value];
      if (existing != null && (existing.isFromLocalAi || !useLocalAi)) {
        return Future<PlainTurkishExplanation>.value(existing);
      }
      final pending = _inFlight[passage.id.value];
      if (pending != null) return pending;
    }

    final future = _compute(passage, useLocalAi: useLocalAi).whenComplete(() {
      _inFlight.remove(passage.id.value);
    });
    _inFlight[passage.id.value] = future;
    return future;
  }

  Future<PlainTurkishExplanation> _compute(
    Passage passage, {
    required bool useLocalAi,
  }) async {
    final termsRes = await _lexiconPort.findTermsInText(
      passage.originalText,
      limit: 12,
    );
    final terms = termsRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <LexiconEntry>[],
    );

    String? aiSummary;
    var keyPoints = const <String>[];
    String? dailyReflection;
    var extraGlossary = const <PlainGlossaryItem>[];
    var fromAi = false;

    if (useLocalAi) {
      final excerpt = _truncate(passage.originalText);
      final engine = _engine;
      final Result<String, DomainFailure> rawRes;
      if (engine is ConversationalInferenceEnginePort) {
        final convPayload =
            'ESER: ${passage.workTitle} · ${passage.chapterPath}\n\nPASAJ:\n$excerpt';
        rawRes = await engine.generateConversationalJson(
          systemInstruction: _conversationalSystemPrompt,
          promptPayload: convPayload,
          maxOutputTokens: 1100,
          temperature: 0.35,
        );
      } else {
        final payload =
            'KULLANICI_ANLATIMI:\nBu pasajın anlamını, varsa temsil ve temel vurgularını atlamadan anlaşılır günümüz Türkçesiyle derinlemesine açıkla.\n\n'
            'IZINLI_PASAJLAR:\n[${passage.id.value}] (${passage.workTitle} / ${passage.chapterPath}): $excerpt';

        rawRes = await _engine.generateConstrainedJson(
          systemInstruction: _systemPrompt,
          promptPayload: payload,
          jsonGrammarSchema: _buildSinglePassageSummaryGbnf(passage.id),
          maxOutputTokens: 560,
        );
      }

      if (rawRes case Success<String, DomainFailure>(:final value)) {
        final parsed = _parseStructuredPayload(value, passage, terms);
        if (parsed != null) {
          aiSummary = parsed.summary;
          keyPoints = parsed.keyPoints;
          dailyReflection = parsed.dailyReflection;
          extraGlossary = parsed.extraGlossary;
          fromAi = true;
        }
      }
    }

    final result = PlainTurkishExplanation(
      passageId: passage.id,
      lexiconTerms: terms,
      plainTurkishSummary: aiSummary,
      keyPoints: keyPoints,
      dailyReflection: dailyReflection,
      extraGlossary: extraGlossary,
      isFromLocalAi: fromAi,
    );
    _cache[passage.id.value] = result;
    return result;
  }

  ({
    String summary,
    List<String> keyPoints,
    String? dailyReflection,
    List<PlainGlossaryItem> extraGlossary,
  })? _parseStructuredPayload(
    String rawJson,
    Passage passage,
    List<LexiconEntry> existingTerms,
  ) {
    try {
      var clean = rawJson.trim();
      final start = clean.indexOf('{');
      final end = clean.lastIndexOf('}');
      if (start >= 0 && end > start) {
        clean = clean.substring(start, end + 1);
      }
      final decoded = jsonDecode(clean);
      if (decoded is! Map<String, Object?>) return null;

      String? summary;
      final direct = decoded['plain_turkish'];
      if (direct is String && direct.trim().length >= 15) {
        summary = direct.trim();
      } else {
        // Legacy in-distribution format: {"claims":[{"claim_type":"passage_summary","text":"..."}]}
        final rawClaims = decoded['claims'];
        if (rawClaims is List<Object?> && rawClaims.isNotEmpty) {
          final parts = <String>[];
          for (final item in rawClaims) {
            if (item is! Map<String, Object?>) continue;
            if (item['contains_personal_verdict'] == true) continue;
            final text = item['text'];
            if (text is String && text.trim().length >= 12) {
              parts.add(text.trim());
            }
          }
          if (parts.isNotEmpty) {
            summary = parts.join('\n\n');
          }
        }
      }

      if (summary == null || !_passesClosedWorldCheck(summary, passage)) {
        return null;
      }

      final keyPoints = <String>[];
      final rawPoints = decoded['key_points'];
      if (rawPoints is List<Object?>) {
        for (final item in rawPoints) {
          if (keyPoints.length >= 4) break;
          if (item is! String) continue;
          final trimmed = item.trim();
          if (trimmed.length < 10) continue;
          if (_passesClosedWorldCheck(trimmed, passage)) {
            keyPoints.add(trimmed);
          }
        }
      }

      String? dailyReflection;
      final rawReflection = decoded['daily_reflection'];
      if (rawReflection is String) {
        final trimmed = rawReflection.trim();
        if (trimmed.length >= 15 && _passesClosedWorldCheck(trimmed, passage)) {
          dailyReflection = trimmed;
        }
      }

      final existingNormalized = <String>{
        for (final entry in existingTerms) _normalizeTerm(entry.headword),
      };
      final extraGlossary = <PlainGlossaryItem>[];
      final rawGlossary = decoded['word_glosses'];
      if (rawGlossary is List<Object?>) {
        for (final item in rawGlossary) {
          if (extraGlossary.length >= 6) break;
          if (item is! Map<String, Object?>) continue;
          final term = (item['term'] as String?)?.trim() ?? '';
          final meaning = (item['meaning'] as String?)?.trim() ?? '';
          if (term.isEmpty || meaning.length < 4) continue;
          final normTerm = _normalizeTerm(term);
          if (!existingNormalized.add(normTerm)) continue;
          if (_passesClosedWorldCheck('$term: $meaning', passage)) {
            extraGlossary.add(PlainGlossaryItem(term: term, meaning: meaning));
          }
        }
      }

      return (
        summary: summary,
        keyPoints: List<String>.unmodifiable(keyPoints),
        dailyReflection: dailyReflection,
        extraGlossary: List<PlainGlossaryItem>.unmodifiable(extraGlossary),
      );
    } catch (_) {
      return null;
    }
  }

  bool _passesClosedWorldCheck(String text, Passage passage) {
    final gate = _gate.filterClaims(
      candidates: <CandidateClaim>[
        CandidateClaim(
          claimType: ClaimType.passageSummary,
          text: text,
          citedPassageIds: <PassageId>[passage.id],
          containsPersonalVerdict: false,
        ),
      ],
      retrievedCitations: <VerifiedCitation>[
        VerifiedCitation(passage: passage, retrievalScore: 1.0),
      ],
    );
    return gate.hasVerifiedClaims;
  }

  static String _normalizeTerm(String raw) {
    return raw
        .replaceAll('İ', 'i')
        .replaceAll('I', 'i')
        .replaceAll('ı', 'i')
        .toLowerCase()
        .replaceAll('ç', 'c')
        .replaceAll('ğ', 'g')
        .replaceAll('ö', 'o')
        .replaceAll('ş', 's')
        .replaceAll('ü', 'u')
        .replaceAll('â', 'a')
        .replaceAll('î', 'i')
        .replaceAll('û', 'u')
        .replaceAll("'", '')
        .replaceAll('’', '')
        .trim();
  }

  static String _truncate(String text) {
    final cleaned = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.length <= _maxPassageChars) return cleaned;
    var cutoff = cleaned.substring(0, _maxPassageChars - 3).trimRight();
    final lastSpace = cutoff.lastIndexOf(' ');
    if (lastSpace > 0) cutoff = cutoff.substring(0, lastSpace);
    return '$cutoff...';
  }
}
