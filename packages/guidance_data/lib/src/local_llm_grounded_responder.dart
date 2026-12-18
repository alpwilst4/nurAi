import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

import 'closed_world_grammar_spec.dart';
import 'local_inference_engine_port.dart';

/// LSP Implementation #2: On-device 2B/4B responder with strict JSON schema lock
/// and ClosedWorldEntailmentGate verification. Automatically degrades to
/// EditorCardOnlyAnswer if zero verified claims survive.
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
      ),
    );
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
