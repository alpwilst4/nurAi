import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

import 'closed_world_grammar_spec.dart';
import 'local_inference_engine_port.dart';

/// LSP Implementation #2: Grounded responder enforcing Closed-World citation whitelisting
/// and [ClosedWorldEntailmentGate] verification. Automatically degrades to
/// [EditorCardOnlyAnswer] if zero verified output survives.
///
/// - When backed by a [ConversationalInferenceEnginePort] (local Metal Gemma 3 / Qwen,
///   ChatGPT OAuth, or BYOK Gemini/OpenAI/Claude), composes a warm, empathetic, human-like
///   Turkish companion reply grounded strictly in the retrieved Risale-i Nur passages.
/// - When backed by a strict GBNF [LocalInferenceEnginePort] (compact mobile 2B/3B runtimes),
///   uses dynamic GBNF token whitelisting with per-passage decomposition on follow-up turns.
final class LocalLlmGroundedResponder implements GroundedResponderPort {
  const LocalLlmGroundedResponder({
    required LocalInferenceEnginePort engine,
    ClosedWorldEntailmentGate? entailmentGate,
    this.maxOutputTokens = 384,
    this.conversationalMaxOutputTokens = 1000,
  })  : _engine = engine,
        _entailmentGate = entailmentGate ?? const ClosedWorldEntailmentGate();

  final LocalInferenceEnginePort _engine;
  final ClosedWorldEntailmentGate _entailmentGate;
  final int maxOutputTokens;
  final int conversationalMaxOutputTokens;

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

  static const String warmCompanionSystemPrompt =
      'Sen karşısındaki insanı gerçekten dinleyen, duygusunu kalpten anlayan, şefkatli, samimi ve sıcak '
      'bir Risale-i Nur sohbet arkadaşısın. Asla "Pasaj şöyle vurgular", "Metin şunu ifade eder" gibi '
      'robotik veya arama motoru dili kullanma; doğrudan karşındaki insanla doğal, akıcı, duygulu ve içten bir '
      'günlük Türkçe ile ("sen" diliyle) konuş.\n'
      'Yanıtını seçilen derinlik seviyesine uygun akıcı paragraflar halinde kur:\n'
      '1) Önce karşındaki kişinin yaşadığı duyguyu, yükü, yorgunluğu veya merakı samimiyetle anladığını kalpten hissettir.\n'
      '2) Yalnızca IZINLI_PASAJLAR metinlerine dayanarak "Bediüzzaman Said Nursî Hazretleri [eser adı]\'nde bu konuda şöyle söylüyor..." '
      'gibi sıcak ve canlı bir anlatımla o pasajlardaki hikmeti, temsilleri ve teselliyi duru günümüz Türkçesiyle açıkla (Osmanlıca kavramları sadeleştir).\n'
      '3) Yalnızca verilen pasajların ruhundan doğan, kalbe ferahlık ve umut verecek nazik, somut, uygulanabilir yönlendirmeler paylaş '
      '("Bu dönemde şöyle bakabilirsin...", "İçin daraldığında şöyle yapabilirsin...").\n'
      'KESİN SINIRLAR:\n'
      '- Yalnızca IZINLI_PASAJLAR içindeki pasaj ID\'lerine atıf yap; uydurma ID veya uydurma alıntı yazma.\n'
      '- Pasaj ID\'lerini ([TR-...] gibi teknik kodları) ASLA reply metninin içine yazma; yalnızca JSON\'daki cited_passage_ids listesine koy.\n'
      '- Risale-i Nur dışından modern psikoloji/terapi tekniği (nefes egzersizi, meditasyon, BDT, terapist), dış filozof/kitap, '
      'tıbbî/ilaç tavsiyesi veya bağlayıcı kişisel fetva ("boşanmalısın", "nikâhın düştü", "kesinlikle günah", "bence şöyle yapmalısın") ekleme.\n'
      '- Yalnızca şu geçerli JSON nesnesini döndür (başka metin veya markdown kodu ekleme):\n'
      '{"detected_theme_codes":["tema"],"reply":"samimi, çok paragraflı Türkçe sohbet cevabı","cited_passage_ids":["PASAJ_ID"],"abstain":false}';

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    final engine = _engine;
    if (engine is ConversationalInferenceEnginePort) {
      return _composeWarmConversational(engine, request);
    }

    if (request.responseIntent == FollowUpIntent.elaborate ||
        request.responseIntent == FollowUpIntent.moreSources ||
        request.responseIntent == FollowUpIntent.simplify) {
      return _composePerPassageDecomposed(request);
    }

    return _composeStandardSingleShot(request);
  }

  Future<Result<GroundedAnswer, DomainFailure>> _composeWarmConversational(
    ConversationalInferenceEnginePort engine,
    GroundedResponseRequest request,
  ) async {
    final profile = _profileForEffort(request.reasoningEffort);
    final topCitations = request.verifiedCitations
        .take(profile.passageCount)
        .toList(growable: false);
    final evidenceBuffer = StringBuffer();
    for (final c in topCitations) {
      final excerpt = _truncatePassageExcerpt(
        c.passage.originalText,
        maxChars: profile.maxPassageChars,
      );
      evidenceBuffer.writeln(
        '[${c.passage.id.value}] (${c.passage.workTitle} · ${c.passage.chapterPath}):\n$excerpt\n',
      );
    }

    final topicAnchor = (request.anchorUserText ?? request.userText).trim();
    final modeDirective = switch (request.responseIntent) {
      FollowUpIntent.elaborate =>
        'SOHBET DURUMU: Kullanıcı "$topicAnchor" konusunu biraz daha detaylı ve derinlemesine açmanı istedi. '
            'Önceki söylenenleri tekrar etmeden, aşağıdaki YENİ devam pasajlarında Bediüzzaman Said Nursî Hazretleri\'nin '
            'getirdiği yeni bakış açılarını sıcak ve akıcı bir sohbet diliyle paylaş.',
      FollowUpIntent.moreSources =>
        'SOHBET DURUMU: Kullanıcı "$topicAnchor" hakkında farklı Risale-i Nur eserlerinden başka örnekler ve pencereler '
            'görmek istedi. Aşağıdaki YENİ kaynaklardan farklı hikmetleri ve tesellileri sıcak bir dille anlat.',
      FollowUpIntent.simplify =>
        'SOHBET DURUMU: Kullanıcı bu konuyu daha sade, ağır kelime olmadan, günlük konuşma diliyle duymak istedi. '
            'Aşağıdaki pasajın özünü son derece duru, şefkatli ve herkesin bir çırpıda anlayacağı bir Türkçeyle açıkla.',
      FollowUpIntent.standard =>
        'SOHBET DURUMU: Kullanıcı içini döküyor veya soru soruyor. Önce duygusunu kalpten anla, sonra Bediüzzaman Said Nursî Hazretleri\'nin '
            'aşağıdaki pasajlarda sunduğu bakış açısını ve bu pasajlardan doğan nazik tavsiyeleri sıcak bir sohbet diliyle paylaş.',
    };

    final payload =
        '$modeDirective\n\n'
        '${profile.depthDirective}\n\n'
        'KULLANICI MESAJI:\n${request.userText}\n\n'
        'IZINLI_PASAJLAR:\n$evidenceBuffer';

    final effectiveMaxTokens = request.reasoningEffort == ReasoningEffort.medium
        ? conversationalMaxOutputTokens
        : profile.maxOutputTokens;
    final effectiveTemperature =
        request.responseIntent == FollowUpIntent.simplify
            ? 0.35
            : profile.temperature;

    final rawOutput = await engine.generateConversationalJson(
      systemInstruction: warmCompanionSystemPrompt,
      promptPayload: payload,
      maxOutputTokens: effectiveMaxTokens,
      temperature: effectiveTemperature,
      reasoningEffort: request.reasoningEffort,
    );

    if (rawOutput case FailureResult<String, DomainFailure>(:final failure)) {
      return FailureResult<GroundedAnswer, DomainFailure>(failure);
    }

    final jsonText = (rawOutput as Success<String, DomainFailure>).value;
    final parsed = _parseConversationalOrClaims(jsonText);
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

    // Verify warm companionReply via ClosedWorldEntailmentGate (strictly enforces
    // retrieved citation IDs + zero therapy/fatwa/external-idea leaks).
    final candidates = <CandidateClaim>[
      if (parsed.reply != null && parsed.reply!.isNotEmpty)
        CandidateClaim(
          claimType: ClaimType.situationBridge,
          text: parsed.reply!,
          citedPassageIds: parsed.replyCitedIds.isNotEmpty
              ? parsed.replyCitedIds
              : <PassageId>[topCitations.first.passage.id],
          containsPersonalVerdict: false,
        ),
      ...parsed.claims,
    ];

    final gateResult = _entailmentGate.filterClaims(
      candidates: candidates,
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

    final hasDedicatedReply =
        parsed.reply != null && parsed.reply!.isNotEmpty;
    final verifiedReply = hasDedicatedReply
        ? gateResult.verifiedClaims.first.text
        : null;
    final verifiedClaims = hasDedicatedReply
        ? (gateResult.verifiedClaims.length > 1
            ? gateResult.verifiedClaims.sublist(1)
            : <VerifiedClaim>[gateResult.verifiedClaims.first])
        : gateResult.verifiedClaims;

    return Success<GroundedAnswer, DomainFailure>(
      VerifiedBridgeAnswer(
        detectedThemeCodes: request.detectedThemeCodes,
        verifiedCitations: request.verifiedCitations,
        verifiedClaims: List<VerifiedClaim>.unmodifiable(verifiedClaims),
        editorCards: request.approvedEditorCards,
        companionReply: verifiedReply,
        boundaryNotice: request.boundaryNotice,
        droppedClaimCount: gateResult.droppedClaimCount,
        responseIntent: request.responseIntent,
        reasoningEffort: request.reasoningEffort,
      ),
    );
  }

  static _EffortProfile _profileForEffort(ReasoningEffort effort) {
    return switch (effort) {
      ReasoningEffort.instant => const _EffortProfile(
          passageCount: 2,
          maxPassageChars: 650,
          maxOutputTokens: 380,
          temperature: 0.40,
          depthDirective:
              'DERİNLİK SEÇİMİ (INSTANT / HIZLI): Sıcak, içten ve doğrudan kalbe dokunan '
              '1–2 kısa ve öz paragraf (yaklaşık 80–110 kelime) halinde net bir teselli ve yönlendirme ver.',
        ),
      ReasoningEffort.medium => const _EffortProfile(
          passageCount: 4,
          maxPassageChars: 1100,
          maxOutputTokens: 1000,
          temperature: 0.50,
          depthDirective:
              'DERİNLİK SEÇİMİ (MEDIUM / DENGELİ): Karşındaki insanın duygusunu içtenlikle '
              'hissedip 2–3 akıcı, zengin ve samimi paragrafla Bediüzzaman Said Nursî Hazretleri\'nin '
              'bu pasajlardaki hikmet ve tesellisini paylaş; kalbe ferahlık veren 1–2 uygulanabilir tavsiye ekle.',
        ),
      ReasoningEffort.high => const _EffortProfile(
          passageCount: 5,
          maxPassageChars: 1200,
          maxOutputTokens: 1400,
          temperature: 0.55,
          depthDirective:
              'DERİNLİK SEÇİMİ (HIGH / DERİN): Derin bir empati ve şefkatle yaklaş; verilen '
              'farklı pasajlardaki mana ve temsilleri bir araya getirerek 3–4 zengin, duygusal '
              've düşündürücü paragrafta Bediüzzaman Said Nursî Hazretleri\'nin bakışını genişçe aç; '
              'günlük hayatta kalbe nefes aldıracak 2–3 samimi yönlendirme sun.',
        ),
      ReasoningEffort.extraHigh => const _EffortProfile(
          passageCount: 5,
          maxPassageChars: 1450,
          maxOutputTokens: 1850,
          temperature: 0.58,
          depthDirective:
              'DERİNLİK SEÇİMİ (EXTRA HIGH / ÇOK DERİN): Acele etmeden, karşındaki insanın iç '
              'dünyasını derinlemesine anlayarak ve her pasajdaki ince hikmetleri, teşbihleri ve '
              'teselli pencerelerini özenle birbirine bağlayarak 4–5 akıcı, derin, kalbe işleyen '
              've kuşatıcı paragraf yaz; Bediüzzaman Said Nursî Hazretleri\'nin bu pasajlarda sunduğu '
              'tefekkür ufkunu duru Türkçeyle bütün incelikleriyle açıkla ve hayata dokunan şefkatli, '
              'somut tavsiyelerle tamamla.',
        ),
    };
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
      final parsed = _parseConversationalOrClaims(jsonText);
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
    final parsed = _parseConversationalOrClaims(jsonText);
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
        companionReply: parsed.reply,
        boundaryNotice: request.boundaryNotice,
        droppedClaimCount: gateResult.droppedClaimCount,
        responseIntent: request.responseIntent,
        reasoningEffort: request.reasoningEffort,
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

  static String _truncatePassageExcerpt(
    String text, {
    int maxChars = maxPassageContextChars,
  }) {
    final cleaned = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.length <= maxChars) {
      return cleaned;
    }
    var cutoff = cleaned.substring(0, maxChars - 3).trimRight();
    final lastSpace = cutoff.lastIndexOf(' ');
    if (lastSpace > 0) {
      cutoff = cutoff.substring(0, lastSpace);
    }
    return '$cutoff...';
  }

  static String _extractJsonObject(String raw) {
    var trimmed = raw.trim();
    if (trimmed.startsWith('```')) {
      final firstNewline = trimmed.indexOf('\n');
      if (firstNewline > 0) {
        trimmed = trimmed.substring(firstNewline + 1);
      }
      if (trimmed.endsWith('```')) {
        trimmed = trimmed.substring(0, trimmed.length - 3);
      }
      trimmed = trimmed.trim();
    }
    final start = trimmed.indexOf('{');
    final end = trimmed.lastIndexOf('}');
    if (start >= 0 && end > start) {
      return trimmed.substring(start, end + 1);
    }
    return trimmed;
  }

  _ParsedModelOutput? _parseConversationalOrClaims(String rawJson) {
    try {
      final decoded = jsonDecode(_extractJsonObject(rawJson));
      if (decoded is! Map<String, Object?>) return null;
      final abstain = decoded['abstain'] == true;

      final rawReply = decoded['reply'];
      final reply = (rawReply is String && rawReply.trim().length >= 12)
          ? rawReply.trim()
          : null;

      final rawReplyIds = decoded['cited_passage_ids'];
      final replyCitedIds = rawReplyIds is List<Object?>
          ? rawReplyIds
              .whereType<String>()
              .where((s) => s.trim().isNotEmpty)
              .map((s) => PassageId(s.trim()))
              .toList(growable: false)
          : const <PassageId>[];

      final rawClaims = decoded['claims'];
      final candidates = <CandidateClaim>[];
      if (rawClaims is List<Object?>) {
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
              .map((s) => PassageId(s.trim()))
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
      }

      if (reply == null && rawClaims is! List<Object?> && !abstain) {
        return null;
      }

      return _ParsedModelOutput(
        abstain: abstain,
        reply: reply,
        replyCitedIds: replyCitedIds,
        claims: candidates,
      );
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

final class _EffortProfile {
  const _EffortProfile({
    required this.passageCount,
    required this.maxPassageChars,
    required this.maxOutputTokens,
    required this.temperature,
    required this.depthDirective,
  });

  final int passageCount;
  final int maxPassageChars;
  final int maxOutputTokens;
  final double temperature;
  final String depthDirective;
}

final class _ParsedModelOutput {
  const _ParsedModelOutput({
    required this.abstain,
    required this.claims,
    this.reply,
    this.replyCitedIds = const <PassageId>[],
  });

  final bool abstain;
  final String? reply;
  final List<PassageId> replyCitedIds;
  final List<CandidateClaim> claims;
}
