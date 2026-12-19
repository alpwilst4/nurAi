import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

import 'closed_world_grammar_spec.dart';
import 'local_inference_engine_port.dart';

/// LSP Implementation #2: On-device 2B/4B responder with strict JSON schema lock
/// and ClosedWorldEntailmentGate verification. Automatically degrades to
/// EditorCardOnlyAnswer if zero verified claims survive.
///
/// For follow-up deepening intents (`elaborate`, `moreSources`, `simplify`), decomposes
/// generation per distinct passage so a compact 2B–4B local model never anchors on and
/// repeats only the first passage.
final class LocalLlmGroundedResponder implements GroundedResponderPort {
  const LocalLlmGroundedResponder({
    required LocalInferenceEnginePort engine,
    ClosedWorldEntailmentGate? entailmentGate,
    this.maxOutputTokens = 384,
  })  : _engine = engine,
        _entailmentGate = entailmentGate ?? const ClosedWorldEntailmentGate();

  final LocalInferenceEnginePort _engine;
  final ClosedWorldEntailmentGate _entailmentGate;
  final int maxOutputTokens;

  static const int maxPassageContextChars = 1100;

  static const String closedWorldSystemPrompt =
      'Sen yalnizca verilen Risale-i Nur pasajlarina dayanan kapali-dunya bir aciklama motorusun. '
      'Asla alinti metni uretme; yalnizca IZINLI_PASAJLAR icindeki passage_id kimliklerine atif yap. '
      'Kulliyat disindan psikoloji, terapi, kisisel gelisim, baska kitap veya kisisel fetva uretme. '
      'Yalnizca su gecerli JSON semasini dondur (ekstra metin veya markdown yazma): '
      '{"detected_theme_codes":["tema_kodu"],"claims":[{"claim_type":"passage_summary|lexical_gloss|situation_bridge",'
      '"text":"kisa Turkce aciklama","cited_passage_ids":["PASAJ_ID"],"contains_personal_verdict":false}],"abstain":false}. '
      'Verilen pasajlar soruyu dogrudan desteklemiyorsa claims dizisini bos birak ve abstain degerini true yap: '
      '{"detected_theme_codes":[],"claims":[],"abstain":true}.';

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    if (request.responseIntent == FollowUpIntent.elaborate ||
        request.responseIntent == FollowUpIntent.moreSources ||
        request.responseIntent == FollowUpIntent.simplify) {
      return _composePerPassageDecomposed(request);
    }

    return _composeStandardSingleShot(request);
  }

  Future<Result<GroundedAnswer, DomainFailure>> _composePerPassageDecomposed(
    GroundedResponseRequest request,
  ) async {
    final maxPassages =
        request.responseIntent == FollowUpIntent.simplify ? 2 : 3;
    final targetCitations =
        request.verifiedCitations.take(maxPassages).toList(growable: false);
    final topic = (request.anchorUserText ?? request.userText).trim();

    final verifiedClaims = <VerifiedClaim>[];
    final violationReasons = <String>[];
    var totalDropped = 0;
    var anyEngineSuccess = false;
    DomainFailure? lastFailure;

    for (final citation in targetCitations) {
      final grammar = _buildSinglePassageSummaryGbnf(citation.passage.id);
      final excerpt = _truncatePassageExcerpt(citation.passage.originalText);

      final instructionLine = switch (request.responseIntent) {
        FollowUpIntent.elaborate =>
          '$topic — bu devam bölümünün getirdiği yeni bakış açısını günümüzün sade Türkçesiyle açıkla.',
        FollowUpIntent.moreSources =>
          '$topic — bu farklı kaynaktaki pasajın konuya getirdiği ek yönü günümüzün sade Türkçesiyle açıkla.',
        FollowUpIntent.simplify =>
          'Bu pasajı günlük, herkesin kolayca anlayabileceği çok sade ve açık Türkçe cümlelerle anlat.',
        FollowUpIntent.standard => request.userText,
      };

      final payload =
          'KULLANICI_ANLATIMI:\n$instructionLine\n\n'
          'IZINLI_PASAJLAR:\n[${citation.passage.id}] '
          '(${citation.passage.workTitle} / ${citation.passage.chapterPath} / ${citation.passage.pageRef}): '
          '$excerpt';

      final rawOutput = await _engine.generateConstrainedJson(
        systemInstruction: closedWorldSystemPrompt,
        promptPayload: payload,
        jsonGrammarSchema: grammar,
        maxOutputTokens: 220,
      );

      if (rawOutput case FailureResult<String, DomainFailure>(:final failure)) {
        lastFailure = failure;
        continue;
      }

      anyEngineSuccess = true;
      final jsonText = (rawOutput as Success<String, DomainFailure>).value;
      final parsed = _parseCandidates(jsonText);
      if (parsed == null || parsed.abstain) {
        continue;
      }

      final gate = _entailmentGate.filterClaims(
        candidates: parsed.claims,
        retrievedCitations: <VerifiedCitation>[citation],
      );
      totalDropped += gate.droppedClaimCount;
      violationReasons.addAll(gate.violationReasons);
      if (gate.hasVerifiedClaims) {
        verifiedClaims.add(gate.verifiedClaims.first);
      }
    }

    if (!anyEngineSuccess && lastFailure != null) {
      return FailureResult<GroundedAnswer, DomainFailure>(lastFailure);
    }

    if (verifiedClaims.isEmpty) {
      return Success<GroundedAnswer, DomainFailure>(
        EditorCardOnlyAnswer(
          detectedThemeCodes: request.detectedThemeCodes,
          verifiedCitations: request.verifiedCitations,
          editorCards: request.approvedEditorCards,
          degradationReason: violationReasons.isEmpty
              ? 'elaboration_degraded_to_verified_passages'
              : 'closed_world_gate_rejected_all_claims:${violationReasons.join(",")}',
          boundaryNotice: request.boundaryNotice,
          responseIntent: request.responseIntent,
        ),
      );
    }

    return Success<GroundedAnswer, DomainFailure>(
      VerifiedBridgeAnswer(
        detectedThemeCodes: request.detectedThemeCodes,
        verifiedCitations: request.verifiedCitations,
        verifiedClaims: List<VerifiedClaim>.unmodifiable(verifiedClaims),
        editorCards: request.approvedEditorCards,
        boundaryNotice: request.boundaryNotice,
        droppedClaimCount: totalDropped,
        responseIntent: request.responseIntent,
      ),
    );
  }

  Future<Result<GroundedAnswer, DomainFailure>> _composeStandardSingleShot(
    GroundedResponseRequest request,
  ) async {
    final allowedIds = request.verifiedCitations
        .map((c) => c.passage.id)
        .toList(growable: false);
    final dynamicGrammar = ClosedWorldGrammarSpec.buildDynamicGbnf(
      allowedPassageIds: allowedIds,
      allowedThemeCodes: request.detectedThemeCodes,
    );

    final evidenceBuffer = StringBuffer();
    for (final c in request.verifiedCitations) {
      final excerpt = _truncatePassageExcerpt(c.passage.originalText);
      evidenceBuffer.writeln(
        '[${c.passage.id}] (${c.passage.workTitle} / ${c.passage.chapterPath} / ${c.passage.pageRef}): '
        '$excerpt',
      );
    }

    final payload =
        'KULLANICI_ANLATIMI:\n${request.userText}\n\nIZINLI_PASAJLAR:\n$evidenceBuffer';

    final rawOutput = await _engine.generateConstrainedJson(
      systemInstruction: closedWorldSystemPrompt,
      promptPayload: payload,
      jsonGrammarSchema: dynamicGrammar,
      maxOutputTokens: maxOutputTokens,
    );

    if (rawOutput case FailureResult<String, DomainFailure>(:final failure)) {
      return FailureResult<GroundedAnswer, DomainFailure>(failure);
    }

    final jsonText = (rawOutput as Success<String, DomainFailure>).value;
    final parsed = _parseCandidates(jsonText);
    if (parsed == null) {
      return Success<GroundedAnswer, DomainFailure>(
        EditorCardOnlyAnswer(
          detectedThemeCodes: request.detectedThemeCodes,
          verifiedCitations: request.verifiedCitations,
          editorCards: request.approvedEditorCards,
          degradationReason: 'malformed_model_json_schema',
          boundaryNotice: request.boundaryNotice,
          responseIntent: request.responseIntent,
        ),
      );
    }

    if (parsed.abstain) {
      return Success<GroundedAnswer, DomainFailure>(
        EditorCardOnlyAnswer(
          detectedThemeCodes: request.detectedThemeCodes,
          verifiedCitations: request.verifiedCitations,
          editorCards: request.approvedEditorCards,
          degradationReason: 'model_abstained_showing_verified_passages',
          boundaryNotice: request.boundaryNotice,
          responseIntent: request.responseIntent,
        ),
      );
    }

    final gateResult = _entailmentGate.filterClaims(
      candidates: parsed.claims,
      retrievedCitations: request.verifiedCitations,
    );

    if (!gateResult.hasVerifiedClaims) {
      return Success<GroundedAnswer, DomainFailure>(
        EditorCardOnlyAnswer(
          detectedThemeCodes: request.detectedThemeCodes,
          verifiedCitations: request.verifiedCitations,
          editorCards: request.approvedEditorCards,
          degradationReason:
              'closed_world_gate_rejected_all_claims:${gateResult.violationReasons.join(",")}',
          boundaryNotice: request.boundaryNotice,
          responseIntent: request.responseIntent,
        ),
      );
    }

    return Success<GroundedAnswer, DomainFailure>(
      VerifiedBridgeAnswer(
        detectedThemeCodes: request.detectedThemeCodes,
        verifiedCitations: request.verifiedCitations,
        verifiedClaims: gateResult.verifiedClaims,
        editorCards: request.approvedEditorCards,
        boundaryNotice: request.boundaryNotice,
        droppedClaimCount: gateResult.droppedClaimCount,
        responseIntent: request.responseIntent,
      ),
    );
  }

  static String _buildSinglePassageSummaryGbnf(PassageId passageId) {
    final escaped = passageId.value
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"');
    return '''
root ::= "{" ws "\\"detected_theme_codes\\"" ws ":" ws "[]" "," ws "\\"claims\\"" ws ":" ws "[" ws claim ws "]" "," ws "\\"abstain\\"" ws ":" ws "false" ws "}"
claim ::= "{" ws "\\"claim_type\\"" ws ":" ws "\\"passage_summary\\"" "," ws "\\"text\\"" ws ":" ws safe-string "," ws "\\"cited_passage_ids\\"" ws ":" ws "[" ws "\\"$escaped\\"" ws "]" "," ws "\\"contains_personal_verdict\\"" ws ":" ws "false" ws "}"
safe-string ::= "\\"" [^"\\\\\\n\\r]{25,380} "\\""
ws ::= [ \\t\\n]*
''';
  }

  static String _truncatePassageExcerpt(String text) {
    final cleaned = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.length <= maxPassageContextChars) {
      return cleaned;
    }
    var cutoff = cleaned.substring(0, maxPassageContextChars - 3).trimRight();
    final lastSpace = cutoff.lastIndexOf(' ');
    if (lastSpace > 0) {
      cutoff = cutoff.substring(0, lastSpace);
    }
    return '$cutoff...';
  }

  _ParsedModelOutput? _parseCandidates(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, Object?>) return null;
      final abstain = decoded['abstain'] == true;
      final rawClaims = decoded['claims'];
      if (rawClaims is! List<Object?>) return null;

      final candidates = <CandidateClaim>[];
      for (final item in rawClaims) {
        if (item is! Map<String, Object?>) continue;
        final text = item['text'];
        final idsRaw = item['cited_passage_ids'];
        final claimTypeRaw = item['claim_type'];
        final verdict = item['contains_personal_verdict'] == true;
        if (text is! String || idsRaw is! List<Object?>) continue;

        final ids = idsRaw
            .whereType<String>()
            .where((s) => s.trim().isNotEmpty)
            .map(PassageId.new)
            .toList(growable: false);

        candidates.add(
          CandidateClaim(
            claimType: _parseClaimType(claimTypeRaw),
            text: text,
            citedPassageIds: ids,
            containsPersonalVerdict: verdict,
          ),
        );
      }

      return _ParsedModelOutput(abstain: abstain, claims: candidates);
    } catch (_) {
      return null;
    }
  }

  ClaimType _parseClaimType(Object? raw) {
    return switch (raw) {
      'passage_summary' => ClaimType.passageSummary,
      'lexical_gloss' => ClaimType.lexicalGloss,
      _ => ClaimType.situationBridge,
    };
  }
}

final class _ParsedModelOutput {
  const _ParsedModelOutput({required this.abstain, required this.claims});

  final bool abstain;
  final List<CandidateClaim> claims;
}
