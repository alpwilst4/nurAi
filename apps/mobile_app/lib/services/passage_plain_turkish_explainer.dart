import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';

/// Result of explaining a single verbatim Risale-i Nur passage in clear modern Turkish,
/// paired with offline Ottoman/Risale vocabulary glosses.
final class PlainTurkishExplanation {
  const PlainTurkishExplanation({
    required this.passageId,
    required this.lexiconTerms,
    this.plainTurkishSummary,
    this.isFromLocalAi = false,
  });

  final PassageId passageId;
  final List<LexiconEntry> lexiconTerms;
  final String? plainTurkishSummary;
  final bool isFromLocalAi;

  bool get hasAnyContent =>
      (plainTurkishSummary != null && plainTurkishSummary!.trim().isNotEmpty) ||
      lexiconTerms.isNotEmpty;
}

/// Produces a clear, closed-world modern Turkish explanation + interactive Ottoman word glosses
/// strictly anchored to a single verified [Passage], never mutating original text.
///
/// Uses the exact in-distribution `passage_summary` JSON schema trained into the on-device
/// Risale-i Nur model (`qwen25-3b-risale-v2b`), locked to the single target `passage_id`.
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

  static const int _maxPassageChars = 1100;

  static const String _systemPrompt =
      'Sen yalnizca verilen Risale-i Nur pasajlarina dayanan kapali-dunya bir aciklama motorusun. '
      'Asla alinti metni uretme; yalnizca IZINLI_PASAJLAR icindeki passage_id kimliklerine atif yap. '
      'Kulliyat disindan psikoloji, terapi, kisisel gelisim, baska kitap veya kisisel fetva uretme. '
      'Yalnizca su gecerli JSON semasini dondur (ekstra metin veya markdown yazma): '
      '{"detected_theme_codes":["tema_kodu"],"claims":[{"claim_type":"passage_summary|lexical_gloss|situation_bridge",'
      '"text":"kisa Turkce aciklama","cited_passage_ids":["PASAJ_ID"],"contains_personal_verdict":false}],"abstain":false}.';

  static String _buildSinglePassageSummaryGbnf(PassageId passageId) {
    final escapedId = passageId.value
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"');
    return '''
root ::= "{" ws "\\"detected_theme_codes\\"" ws ":" ws "[]" "," ws "\\"claims\\"" ws ":" ws "[" ws claim ("," ws claim){0,1} ws "]" "," ws "\\"abstain\\"" ws ":" ws "false" ws "}"
claim ::= "{" ws "\\"claim_type\\"" ws ":" ws "\\"passage_summary\\"" "," ws "\\"text\\"" ws ":" ws safe-string "," ws "\\"cited_passage_ids\\"" ws ":" ws "[" ws "\\"$escapedId\\"" ws "]" "," ws "\\"contains_personal_verdict\\"" ws ":" ws "false" ws "}"
safe-string ::= "\\"" [^"\\\\\\n\\r]{20,420} "\\""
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
      limit: 8,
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
  }) {
    final existing = _cache[passage.id.value];
    if (existing != null && (existing.isFromLocalAi || !useLocalAi)) {
      return Future<PlainTurkishExplanation>.value(existing);
    }
    final pending = _inFlight[passage.id.value];
    if (pending != null) return pending;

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
      limit: 8,
    );
    final terms = termsRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <LexiconEntry>[],
    );

    String? aiSummary;
    var fromAi = false;

    if (useLocalAi) {
      final excerpt = _truncate(passage.originalText);
      final engine = _engine;
      final Result<String, DomainFailure> rawRes;
      if (engine is ConversationalInferenceEnginePort) {
        final convPayload =
            'ESER: ${passage.workTitle} · ${passage.chapterPath}\n\nPASAJ:\n$excerpt';
        rawRes = await engine.generateConversationalJson(
          systemInstruction:
              'Sen verilen Risale-i Nur pasajını günümüzün çok sade, akıcı ve kolay anlaşılır '
              'Türkçesiyle 2 ila 3 kısa cümlede açıklayan kapalı-dünya bir yardımcısin. '
              'Asla pasaj dışından psikoloji, terapi, başka kitap veya kişisel fetva ekleme. '
              'Yalnızca şu geçerli JSON nesnesini döndür: {"plain_turkish":"anlaşılır Türkçe açıklama"}.',
          promptPayload: convPayload,
          maxOutputTokens: 280,
          temperature: 0.25,
        );
      } else {
        final payload =
            'KULLANICI_ANLATIMI:\nBu pasajı günümüzün sade, kolay anlaşılır Türkçesiyle kısaca açıkla.\n\n'
            'IZINLI_PASAJLAR:\n[${passage.id.value}] (${passage.workTitle} / ${passage.chapterPath}): $excerpt';

        rawRes = await _engine.generateConstrainedJson(
          systemInstruction: _systemPrompt,
          promptPayload: payload,
          jsonGrammarSchema: _buildSinglePassageSummaryGbnf(passage.id),
          maxOutputTokens: 260,
        );
      }

      if (rawRes case Success<String, DomainFailure>(:final value)) {
        final extracted = _parseSummary(value);
        if (extracted != null && _passesClosedWorldCheck(extracted, passage)) {
          aiSummary = extracted;
          fromAi = true;
        }
      }
    }

    final result = PlainTurkishExplanation(
      passageId: passage.id,
      lexiconTerms: terms,
      plainTurkishSummary: aiSummary,
      isFromLocalAi: fromAi,
    );
    _cache[passage.id.value] = result;
    return result;
  }

  String? _parseSummary(String rawJson) {
    try {
      var clean = rawJson.trim();
      final start = clean.indexOf('{');
      final end = clean.lastIndexOf('}');
      if (start >= 0 && end > start) {
        clean = clean.substring(start, end + 1);
      }
      final decoded = jsonDecode(clean);
      if (decoded is! Map<String, Object?>) return null;

      // Primary in-distribution format: {"claims":[{"claim_type":"passage_summary","text":"..."}]}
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
          return parts.join(' ');
        }
      }

      // Secondary compatible format: {"plain_turkish":"..."}
      final direct = decoded['plain_turkish'];
      if (direct is String && direct.trim().length >= 15) {
        return direct.trim();
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  bool _passesClosedWorldCheck(String summary, Passage passage) {
    final gate = _gate.filterClaims(
      candidates: <CandidateClaim>[
        CandidateClaim(
          claimType: ClaimType.passageSummary,
          text: summary,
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

  static String _truncate(String text) {
    final cleaned = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.length <= _maxPassageChars) return cleaned;
    var cutoff = cleaned.substring(0, _maxPassageChars - 3).trimRight();
    final lastSpace = cutoff.lastIndexOf(' ');
    if (lastSpace > 0) cutoff = cutoff.substring(0, lastSpace);
    return '$cutoff...';
  }
}
