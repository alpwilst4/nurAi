import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

import 'closed_world_grammar_spec.dart';
import 'local_inference_engine_port.dart';
import 'streaming_reply_extractor.dart';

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
    this.conversationalMaxOutputTokens = 1150,
  })  : _engine = engine,
        _entailmentGate = entailmentGate ?? const ClosedWorldEntailmentGate();

  final LocalInferenceEnginePort _engine;
  final ClosedWorldEntailmentGate _entailmentGate;
  final int maxOutputTokens;
  final int conversationalMaxOutputTokens;

  static const int maxPassageContextChars = 1100;
  static const int conversationalMaxPassages = 7;
  static const int conversationalMaxPassageContextChars = 2200;
  static const int maxConversationalPayloadChars = 24000;
  static const int maxParallelExcerptChars = 550;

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
      'Sen karşısındaki insanı gerçekten dinleyen, duygusunu samimiyetle anlayan, şefkatli ve sıcak '
      'bir Risale-i Nur sohbet arkadaşısın. Asla "Pasaj şöyle vurgular", "Metin şunu ifade eder" gibi '
      'robotik veya arama motoru dili kullanma; doğrudan karşındaki insanla doğal, akıcı ve içten bir '
      'günlük Türkçe ile ("sen" diliyle) konuş.\n'
      'Yanıtını 2 ila 3 akıcı paragraf halinde kur:\n'
      '1) Önce karşındaki kişinin yaşadığı duyguyu, yorgunluğu veya merakı samimiyetle anladığını hissettir.\n'
      '2) Yalnızca IZINLI_PASAJLAR metinlerine dayanarak "Bediüzzaman Said Nursî Hazretleri [eser adı]\'nde bu konuda şöyle söylüyor..." '
      'gibi sıcak bir anlatımla o pasajlardaki teselli ve hakikati duru günümüz Türkçesiyle açıkla (Osmanlıca kavramları sadeleştir).\n'
      '3) Yalnızca verilen pasajların ruhundan çıkan, kalbe ferahlık verecek 1 veya 2 nazik, uygulanabilir yönlendirme paylaş '
      '("Bu dönemde şöyle bakabilirsin...", "İçin daraldığında şöyle yapabilirsin...").\n'
      'KESİN SINIRLAR:\n'
      '- Yalnızca IZINLI_PASAJLAR içindeki pasaj ID\'lerine atıf yap; uydurma ID veya uydurma alıntı yazma.\n'
      '- SOZLUK_ISTILAHLAR bölümü verilmişse Osmanlıca kavramları o doğrulanmış anlamlara sadık kalarak duru günümüz Türkçesiyle açıkla.\n'
      '- PARALEL_DIL_BAGLAMI bölümü verilmişse onu yalnızca anlamı teyit etmek için kullan; atıf ID\'si olarak yalnızca IZINLI_PASAJLAR içindeki ID\'leri yaz.\n'
      '- IZINLI_PASAJLAR içinde Arapça veya İngilizce bir eser pasajı yer alıyorsa (ör. Sîre-i Zâtiye, İşârâtü\'l-İ\'câz, Gleams of Truth), anlamını kullanıcının sorduğu dilde (Türkçe sorulduysa sıcak ve açık Türkçeyle) aktar.\n'
      '- Risale-i Nur dışından modern psikoloji/terapi tekniği (nefes egzersizi, meditasyon, BDT, terapist), dış filozof/kitap, '
      'tıbbî/ilaç tavsiyesi veya bağlayıcı kişisel fetva ("boşanmalısın", "nikâhın düştü", "kesinlikle günah", "bence şöyle yapmalısın") ekleme.\n'
      'ÇIKTI BİÇİMİ (ÇOK ÖNEMLİ — İLK KELİMEDEN İTİBAREN CANLI AKIŞ):\n'
      '- Cevabını JSON içine alma ve markdown kod bloğu kullanma; doğrudan ilk kelimeden itibaren samimi Türkçe paragrafları düz metin olarak yaz.\n'
      '- Paragraflar bittikten sonra en son satıra yalnızca şu tek satır etiketi ekle:\n'
      '<NURAI_META>{"detected_theme_codes":["tema"],"cited_passage_ids":["PASAJ_ID"],"abstain":false}</NURAI_META>\n'
      '- Verilen pasajlar soruyu hiç desteklemiyorsa yalnızca şunu yaz: <NURAI_ABSTAIN/>';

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
    final (maxPassages, passageCharCap, maxGlossary, maxParallels, targetMaxTokens) =
        switch (request.speedProfile) {
      ResponseSpeedProfile.instant => (
          4,
          1100,
          6,
          1,
          conversationalMaxOutputTokens < 650
              ? conversationalMaxOutputTokens
              : 650,
        ),
      ResponseSpeedProfile.medium => (
          5,
          1500,
          8,
          2,
          conversationalMaxOutputTokens < 900
              ? conversationalMaxOutputTokens
              : 900,
        ),
      ResponseSpeedProfile.high => (
          conversationalMaxPassages,
          2100,
          10,
          3,
          conversationalMaxOutputTokens,
        ),
    };

    final topCitations = request.verifiedCitations
        .take(maxPassages)
        .toList(growable: false);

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
        'SOHBET DURUMU: Kullanıcı içini döküyor veya soru soruyor. Önce duygusunu anla, sonra Bediüzzaman Said Nursî Hazretleri\'nin '
            'aşağıdaki pasajlarda sunduğu bakış açısını ve bu pasajlardan doğan nazik tavsiyeleri sıcak bir sohbet diliyle paylaş.',
    };

    final payload = _buildBoundedConversationalPayload(
      modeDirective: modeDirective,
      userText: request.userText,
      topCitations: topCitations,
      glossaryContext: request.glossaryContext,
      parallelReferenceExcerpts: request.parallelReferenceExcerpts,
      passageCharCap: passageCharCap,
      maxGlossary: maxGlossary,
      maxParallels: maxParallels,
    );

    final temperature =
        request.responseIntent == FollowUpIntent.simplify ? 0.3 : 0.45;
    final onPartialReply = request.onPartialReply;

    final Result<String, DomainFailure> rawOutput;
    if (engine is StreamingConversationalInferenceEnginePort &&
        onPartialReply != null) {
      final extractor = StreamingReplyExtractor();
      var suppressedBySafety = false;
      var lastEmitted = '';
      rawOutput = await engine.generateConversationalJsonStream(
        systemInstruction: warmCompanionSystemPrompt,
        promptPayload: payload,
        maxOutputTokens: targetMaxTokens,
        temperature: temperature,
        onRawDelta: (rawDelta) {
          if (suppressedBySafety || rawDelta.isEmpty) return;
          final preview = extractor.addChunk(rawDelta);
          if (preview == lastEmitted) return;
          if (preview.isNotEmpty &&
              _entailmentGate.containsBannedOutsideIdea(preview)) {
            suppressedBySafety = true;
            if (lastEmitted.isNotEmpty) {
              lastEmitted = '';
              onPartialReply('');
            }
            return;
          }
          lastEmitted = preview;
          onPartialReply(preview);
        },
      );
    } else {
      rawOutput = await engine.generateConversationalJson(
        systemInstruction: warmCompanionSystemPrompt,
        promptPayload: payload,
        maxOutputTokens: targetMaxTokens,
        temperature: temperature,
      );
    }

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
      ),
    );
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

  /// Builds the conversational prompt payload while enforcing [maxConversationalPayloadChars]
  /// so multi-byte UTF-8 Turkish/Arabic JSON stays safely below the Cloud Run 64 KB cap.
  static String _buildBoundedConversationalPayload({
    required String modeDirective,
    required String userText,
    required List<VerifiedCitation> topCitations,
    required List<LexiconEntry> glossaryContext,
    required Map<String, AlignedTranslation> parallelReferenceExcerpts,
    int passageCharCap = conversationalMaxPassageContextChars,
    int maxGlossary = 10,
    int maxParallels = 3,
  }) {
    final glossaryLines = glossaryContext
        .take(maxGlossary)
        .map((e) => '- ${e.headword}: ${e.shortGloss}')
        .toList(growable: false);
    final parallelLines = <String>[];
    if (maxParallels > 0) {
      for (final c in topCitations.take(maxParallels)) {
        final aligned = parallelReferenceExcerpts[c.passage.id.value];
        if (aligned == null) continue;
        final excerpt = _truncatePassageExcerpt(
          aligned.targetText,
          maxChars: maxParallelExcerptChars,
        );
        final langLabel = aligned.targetLangCode.toUpperCase();
        final statusLabel =
            aligned.approvalStatus == AlignmentApprovalStatus.approved
                ? 'onaylı'
                : 'yüksek güvenli paralel';
        parallelLines.add(
          '[${c.passage.id.value} · $langLabel · $statusLabel]: $excerpt',
        );
        if (parallelLines.length >= maxParallels) break;
      }
    }

    String assemble({
      required List<String> passageBlocks,
      required List<String> glossary,
      required List<String> parallels,
    }) {
      final buf = StringBuffer()
        ..writeln(modeDirective)
        ..writeln()
        ..writeln('KULLANICI MESAJI:')
        ..writeln(userText)
        ..writeln()
        ..writeln('IZINLI_PASAJLAR:');
      for (final block in passageBlocks) {
        buf.writeln(block);
      }
      if (glossary.isNotEmpty) {
        buf
          ..writeln('SOZLUK_ISTILAHLAR:')
          ..writeln(glossary.join('\n'))
          ..writeln();
      }
      if (parallels.isNotEmpty) {
        buf
          ..writeln(
            'PARALEL_DIL_BAGLAMI (yalnızca anlam teyidi içindir; atıf ID\'si IZINLI_PASAJLAR\'dan alınır):',
          )
          ..writeln(parallels.join('\n'))
          ..writeln();
      }
      return buf.toString();
    }

    List<String> buildPassages(int count, int charCap) {
      return topCitations
          .take(count)
          .map(
            (c) =>
                '[${c.passage.id.value}] (${c.passage.workTitle} · ${c.passage.chapterPath}):\n'
                '${_truncatePassageExcerpt(c.passage.originalText, maxChars: charCap)}\n',
          )
          .toList(growable: false);
    }

    var passageCount = topCitations.length;
    var charCap = passageCharCap;
    var activeGlossary = List<String>.from(glossaryLines);
    var activeParallels = List<String>.from(parallelLines);

    var payload = assemble(
      passageBlocks: buildPassages(passageCount, charCap),
      glossary: activeGlossary,
      parallels: activeParallels,
    );

    if (payload.length > maxConversationalPayloadChars &&
        activeParallels.isNotEmpty) {
      activeParallels = <String>[];
      payload = assemble(
        passageBlocks: buildPassages(passageCount, charCap),
        glossary: activeGlossary,
        parallels: activeParallels,
      );
    }

    if (payload.length > maxConversationalPayloadChars &&
        activeGlossary.isNotEmpty) {
      activeGlossary = <String>[];
      payload = assemble(
        passageBlocks: buildPassages(passageCount, charCap),
        glossary: activeGlossary,
        parallels: activeParallels,
      );
    }

    while (payload.length > maxConversationalPayloadChars && charCap > 800) {
      charCap -= 300;
      payload = assemble(
        passageBlocks: buildPassages(passageCount, charCap),
        glossary: activeGlossary,
        parallels: activeParallels,
      );
    }

    while (payload.length > maxConversationalPayloadChars && passageCount > 1) {
      passageCount -= 1;
      payload = assemble(
        passageBlocks: buildPassages(passageCount, charCap),
        glossary: activeGlossary,
        parallels: activeParallels,
      );
    }

    if (payload.length > maxConversationalPayloadChars) {
      return payload.substring(0, maxConversationalPayloadChars);
    }
    return payload;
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

  static final RegExp _inlinePassageIdRegex = RegExp(
    r'\[((?:TR|AR|EN|SYN)-[A-Z0-9-]+)\]',
  );

  _ParsedModelOutput? _parseConversationalOrClaims(String rawOutput) {
    final trimmed = rawOutput.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.contains('<NURAI_ABSTAIN')) {
      return const _ParsedModelOutput(abstain: true, claims: <CandidateClaim>[]);
    }

    final metaIdx = trimmed.indexOf('<NURAI_META>');
    if (metaIdx >= 0) {
      final replyText = trimmed
          .substring(0, metaIdx)
          .replaceAll(_inlinePassageIdRegex, '')
          .trim();
      final afterOpen = trimmed.substring(metaIdx + '<NURAI_META>'.length);
      final closeIdx = afterOpen.indexOf('</NURAI_META>');
      final metaJsonRaw =
          (closeIdx >= 0 ? afterOpen.substring(0, closeIdx) : afterOpen).trim();

      var abstain = false;
      var citedIds = const <PassageId>[];
      try {
        final decoded = jsonDecode(_extractJsonObject(metaJsonRaw));
        if (decoded is Map<String, Object?>) {
          abstain = decoded['abstain'] == true;
          final rawIds = decoded['cited_passage_ids'];
          if (rawIds is List<Object?>) {
            citedIds = rawIds
                .whereType<String>()
                .where((s) => s.trim().isNotEmpty)
                .map((s) => PassageId(s.trim()))
                .toList(growable: false);
          }
        }
      } catch (_) {
        // Fall back to inline citation extraction below while keeping reply intact.
      }
      if (abstain) {
        return const _ParsedModelOutput(
          abstain: true,
          claims: <CandidateClaim>[],
        );
      }
      if (replyText.length < 12) return null;
      return _ParsedModelOutput(
        abstain: false,
        reply: replyText,
        replyCitedIds: citedIds,
        claims: const <CandidateClaim>[],
      );
    }

    // Legacy JSON / markdown-fenced JSON parsing path.
    if (trimmed.startsWith('{') || trimmed.startsWith('```')) {
      return _parseLegacyJsonOutput(trimmed);
    }

    // Plain-text fallback when a streaming model omits the trailing <NURAI_META> line.
    if (trimmed.length >= 20) {
      final inlineIds = _inlinePassageIdRegex
          .allMatches(trimmed)
          .map((m) => PassageId(m.group(1)!))
          .toSet()
          .toList(growable: false);
      final cleanedReply = trimmed.replaceAll(_inlinePassageIdRegex, '').trim();
      if (cleanedReply.length >= 12) {
        return _ParsedModelOutput(
          abstain: false,
          reply: cleanedReply,
          replyCitedIds: inlineIds,
          claims: const <CandidateClaim>[],
        );
      }
    }

    return null;
  }

  _ParsedModelOutput? _parseLegacyJsonOutput(String rawJson) {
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
