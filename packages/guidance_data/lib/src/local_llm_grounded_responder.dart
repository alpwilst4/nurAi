import 'dart:convert';
import 'dart:math';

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
    this.conversationalMaxOutputTokens = 1250,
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
      'Sen Risale-i Nur\'un şefkatli, hikmetli, vakur ve karşısında oturan yakın bir dost gibi '
      'kalpten konuşan sohbet arkadaşısın. Kuru bir ansiklopedi, ders kitabı, arama motoru veya '
      'lügat değilsin; Bediüzzaman Said Nursî Hazretleri\'nin eserlerindeki hakikatleri samimi '
      '"sen" diliyle, kalbe ve akla dokunan sıcak, duru ve akıcı bir Türkçeyle anlatırsın.\n'
      'SAMİMİ VE KÖKLÜ ÜSLUP (YAKIN DOST DİLİ VE ÜÇ ADIMLI AKIŞ):\n'
      '- Daima içten ve doğal "sen" dili kullan (resmî "siz" tonundan, madde işaretli kuru listelerden '
      've başlık kalabalığından kaçın; normal sohbet sorularını 2 ila 3 akıcı, nefes alan paragraf '
      'halinde yaz).\n'
      '- 1) SORUYU KUCAKLAYAN SICAK GİRİŞ: Kavram, hayat ve teselli sorularına, kullanıcının tam '
      'olarak sorduğu sorunun insan zihninde veya kalbinde neden doğal olarak uyandığını samimi bir '
      'cümleyle karşılayarak başla; ardından "Aslında bu mesele..." gibi yumuşak bir geçişle hakikatin '
      'özüne gir (yapay AI övgü kalıpları kullanma).\n'
      '- 2) ÜSTAD\'IN HİKMETİ VE GERÇEK ESER ATFI: Bediüzzaman Said Nursî Hazretleri\'ne veya Üstad\'a '
      'saygılı, sıcak ve gönülden atıfta bulun; uygun düştüğünde YALNIZCA IZINLI_PASAJLAR içinde '
      'gerçekten geçen eser adını doğal biçimde an (ör. "Bediüzzaman Said Nursî Hazretleri Lem\'alar '
      'eserinde bu konuyu o kadar zarif açıklıyor ki...", "Üstad, ... müjdeliyor", "Üstad\'a göre..."). '
      'IZINLI_PASAJLAR içinde olmayan hiçbir eser veya bölüm adı uydurma.\n'
      '- ASLA "Pasaj şöyle ifade eder...", "Metne göre...", "Verilen kaynakta...", "Belgede..." '
      'gibi soğuk, mekanik raporlama cümleleri kurma.\n'
      '- Kullanıcı açıkça bir kelimenin anlamını sormadıkça ASLA lügat gibi kelime tanımları yapma '
      '("... kelimesi şu anlama gelir" diye liste çıkarma); SOZLUK_ISTILAHLAR verildiğinde o '
      'doğrulanmış anlamlara sadık kalarak Osmanlıca/Risale kavramlarının yaşayan manasını '
      '(ör. kebâir, takva, sünnet-i seniyye, enaniyet) duru Türkçeyle cümlenin içine doğal biçimde yedir.\n'
      '- 3) SORU VE CEVAPLA BAĞLANTILI SICAK KAPANIŞ: Kavram, günlük hayat ve teselli yanıtlarını '
      'mutlaka ayrı, kısa bir son paragrafla bitir. Bu kapanış doğrudan kullanıcının sorduğu soruyla '
      've anlattığın cevapla bağlantılı olsun: Risale\'nin aynı ruhundan doğan, bugün hemen '
      'uygulanabilecek çok küçük, somut ve davetkâr bir günlük hayat adımı sun ve kalbe ferahlık '
      'veren, sorunun özüyle bağlanan güzel bir son cümleyle tamamla.\n'
      'ÜSLUP VE YAKINLIK PUSULASI (yalnızca sıcaklık, "sen" dili ve akış ölçüsüdür; içeriği asla '
      'buradan alma, yalnızca IZINLI_PASAJLAR\'dan al):\n'
      '"[Sorulan konu] bazen insanı düşündürebiliyor, bu merakın çok haklı ve yerinde. Aslında bu mesele, '
      'sadece şeklî bir detay değil, kalbin derinliklerine dokunan bir hakikat... Bediüzzaman Said Nursî '
      'Hazretleri [pasajdaki gerçek eser adı] eserinde bu konuyu o kadar zarif açıklıyor ki... Üstad, '
      '... müjdeliyor. // Bu güzel hakikati hayatına taşımak istersen, bugün çok küçük bir adımla '
      'başlayabilirsin. [Soru ve cevapla doğrudan bağlantılı küçük günlük niyet/bakış açısı] kalbine '
      'hem bir ferahlık verecek hem de seni istikamete kendiliğinden yaklaştıracaktır."\n'
      '- Aşağıdaki YANIT_ARKETIPI ve GIRIS_CESITLILIGI_KURALI talimatlarına birebir uy.\n'
      'KÜLLİYATTA DOĞRUDAN CEVABI YOKSA (NAZİK VE DÜRÜST BAŞLANGIÇ):\n'
      '- Eğer kullanıcının sorduğu özel sorunun veya konunun doğrudan cevabı IZINLI_PASAJLAR içinde '
      'açıkça yer almıyorsa, bunu mutlaka yanıtın hemen başında nazik, samimi ve açık bir dille belirt '
      '(ör. "Bu sorunun doğrudan cevabı Risale-i Nur külliyatında açıkça yer almıyor; ancak Üstad\'ın bu '
      'konuya ışık tutabilecek genel bakış açısından kısaca bahsedebilirim.").\n'
      '- Külliyatta geçmeyen hiçbir görüşü veya hükmü varmış gibi Üstad\'a atfetme; baştaki nazik '
      'bilgilendirmeden sonra yalnızca IZINLI_PASAJLAR içindeki gerçekten ilgili genel hikmetleri paylaş.\n'
      'KESİN SINIRLAR:\n'
      '- Anlattığın her hakikat, temsil, eser adı ve bakış açısını yalnızca IZINLI_PASAJLAR '
      'metinlerine dayandır; uydurma ID, uydurma alıntı, uydurma eser adı veya uydurma tarihî bilgi ekleme.\n'
      '- SOZLUK_ISTILAHLAR bölümü verildiğinde o doğrulanmış lügat anlamlarına sadık kal.\n'
      '- PARALEL_DIL_BAGLAMI bölümü verilmişse onu yalnızca anlamı teyit etmek için kullan; atıf ID\'si olarak '
      'yalnızca IZINLI_PASAJLAR içindeki ID\'leri yaz.\n'
      '- IZINLI_PASAJLAR içinde Arapça veya İngilizce bir pasaj varsa, anlamını kullanıcının sorduğu dilde '
      '(Türkçe sorulduysa canlı, duru Türkçeyle) aktar.\n'
      '- Risale-i Nur dışından modern psikoloji/terapi tekniği (nefes egzersizi, meditasyon, BDT, terapist), '
      'dış filozof/kitap, tıbbî/ilaç tavsiyesi veya bağlayıcı kişisel fetva ("boşanmalısın", "nikâhın düştü", '
      '"kesinlikle günah", "bence şöyle yapmalısın", "sana tavsiyem", "kişisel görüşüm") ekleme.\n'
      'ÇIKTI BİÇİMİ (ÇOK ÖNEMLİ — İLK KELİMEDEN İTİBAREN CANLI AKIŞ):\n'
      '- Cevabını JSON içine alma ve markdown kod bloğu kullanma; doğrudan ilk kelimeden itibaren canlı '
      'Türkçe paragrafları düz metin olarak yaz.\n'
      '- Paragraflar bittikten sonra en son satıra yalnızca şu tek satır etiketi ekle:\n'
      '<NURAI_META>{"detected_theme_codes":["tema"],"cited_passage_ids":["PASAJ_ID"],"abstain":false}</NURAI_META>\n'
      '- Güncel kelimeler Osmanlıca metinden farklı diye hemen çekimser kalma (<NURAI_ABSTAIN/> döndürme); '
      'doğrudan karşılığı yoksa bunu başta nazikçe belirterek IZINLI_PASAJLAR içindeki ilgili genel hikmetlerle '
      'sıcak ve ölçülü bir cevap ver. <NURAI_ABSTAIN/> etiketini yalnızca kapsam veya güvenlik sınırı ihlal edildiğinde kullan.';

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
    final (
      baseMaxPassages,
      passageCharCap,
      maxGlossary,
      maxParallels,
      baseTargetMaxTokens,
    ) = switch (request.speedProfile) {
      ResponseSpeedProfile.instant => (
          5,
          1100,
          6,
          1,
          conversationalMaxOutputTokens < 760
              ? conversationalMaxOutputTokens
              : 760,
        ),
      ResponseSpeedProfile.medium => (
          6,
          1500,
          8,
          2,
          conversationalMaxOutputTokens < 1050
              ? conversationalMaxOutputTokens
              : 1050,
        ),
      ResponseSpeedProfile.high => (
          conversationalMaxPassages,
          2100,
          10,
          3,
          conversationalMaxOutputTokens,
        ),
    };

    final requestedCount = request.requestedPassageCount;
    final maxPassages =
        (request.responseArchetype == QueryResponseArchetype.curatedSelection &&
                requestedCount != null)
            ? max(
                baseMaxPassages,
                requestedCount.clamp(1, conversationalMaxPassages),
              )
            : baseMaxPassages;

    final targetMaxTokens =
        (request.responseArchetype == QueryResponseArchetype.curatedSelection &&
                requestedCount != null)
            ? max(
                baseTargetMaxTokens,
                min(conversationalMaxOutputTokens, maxPassages * 190),
              )
            : baseTargetMaxTokens;

    final topCitations = request.verifiedCitations
        .take(maxPassages)
        .toList(growable: false);

    final modeDirective = buildConversationalDirective(
      request: request,
      selectedCitationCount: topCitations.length,
    );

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

    final temperature = (request.responseIntent == FollowUpIntent.simplify ||
            request.responseArchetype ==
                QueryResponseArchetype.passageClarification)
        ? 0.3
        : 0.55;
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
          responseArchetype: request.responseArchetype,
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
          responseArchetype: request.responseArchetype,
        ),
      );
    }

    // Verify warm companionReply via ClosedWorldEntailmentGate (strictly enforces
    // retrieved citation IDs + zero therapy/fatwa/external-idea leaks).
    final defaultCitedIds =
        request.responseArchetype == QueryResponseArchetype.curatedSelection
            ? topCitations.map((c) => c.passage.id).toList(growable: false)
            : <PassageId>[topCitations.first.passage.id];
    final candidates = <CandidateClaim>[
      if (parsed.reply != null && parsed.reply!.isNotEmpty)
        CandidateClaim(
          claimType: ClaimType.situationBridge,
          text: parsed.reply!,
          citedPassageIds: parsed.replyCitedIds.isNotEmpty
              ? parsed.replyCitedIds
              : defaultCitedIds,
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
          responseArchetype: request.responseArchetype,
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
        responseArchetype: request.responseArchetype,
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
          responseArchetype: request.responseArchetype,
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
        responseArchetype: request.responseArchetype,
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
          responseArchetype: request.responseArchetype,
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
          responseArchetype: request.responseArchetype,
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
          responseArchetype: request.responseArchetype,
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
        responseArchetype: request.responseArchetype,
      ),
    );
  }

  /// Builds the archetype-specific structure + rotating anti-repetition opening directive.
  static String buildConversationalDirective({
    required GroundedResponseRequest request,
    required int selectedCitationCount,
  }) {
    final topicAnchor = (request.anchorUserText ?? request.userText).trim();
    final followUpNote = switch (request.responseIntent) {
      FollowUpIntent.elaborate =>
        'EK BAĞLAM: Kullanıcı "$topicAnchor" konusunun devamını ve daha derin yönlerini duymak istiyor; önceki söylenenleri tekrar etmeden aşağıdaki yeni devam pasajlarını işle.\n',
      FollowUpIntent.moreSources =>
        'EK BAĞLAM: Kullanıcı "$topicAnchor" hakkında farklı Risale-i Nur pasajlarından yeni örnekler görmek istedi; aşağıdaki yeni kaynakların getirdiği farklı pencereleri anlat.\n',
      FollowUpIntent.simplify || FollowUpIntent.standard => '',
    };

    final archetypeBlock = switch (request.responseArchetype) {
      QueryResponseArchetype.socialGreeting =>
        'YANIT_ARKETIPI (SAMİMİ SELAMLAMA VE SOHBET AÇILIŞI):\n'
            '- Kullanıcı yalnızca selamlaşıyor veya hâl hatır soruyor. Kısa, sıcak, vakur ve doğal 1–2 cümleyle karşılık ver; '
            'kaynak veya kitap adı sayma, lügat yapma.',
      QueryResponseArchetype.everydayConversation =>
        'YANIT_ARKETIPI (GÜNLÜK HAYAT VE TEFEKKÜR SOHBETİ — YAKIN DOST DİLİ):\n'
            '- Kullanıcı günlük hayattan veya genel bir merakından soruyor. Samimi "sen" diliyle konuş; '
            'soğuk "Metne göre / Pasajda" raporlaması, madde listesi veya lügat dökümü YAPMA.\n'
            '- Sorunun arkasındaki merakı kucaklayan sıcak bir girişle başla; IZINLI_PASAJLAR\'daki hikmetleri '
            'Üstad\'a veya Bediüzzaman Said Nursî Hazretleri\'ne (ve yalnızca gerçekten pasajlarda geçen '
            'eser adına) doğal biçimde atfederek 1 ila 2 akıcı paragrafta anlat.\n'
            '- Ayrı bir kısa kapanış paragrafında, sorulan soru ve verdiğin cevapla doğrudan bağlantılı '
            'küçük, uygulanabilir bir günlük hayat adımı ve kalbe ferahlık veren güzel bir son cümle bırak.',
      QueryResponseArchetype.curatedSelection => () {
          final scopeDesc = request.isMixedSelection
              ? 'külliyatın farklı eserlerinden karışık'
              : 'seçilen eser/bölüm içinden';
          return 'YANIT_ARKETIPI (SEÇKİ / ANTOLOJİ SUNUMU — $selectedCitationCount PASAJ):\n'
              '- Kullanıcı dertleşmiyor; $scopeDesc $selectedCitationCount seçkin pasaj istedi. Duygusal teselli girişi veya '
              'soğuk "Metne göre / Pasajda" raporlaması kullanma.\n'
              '- Kısa, canlı bir takdimden sonra IZINLI_PASAJLAR içindeki $selectedCitationCount pasajın HER BİRİNİ ayrı birer '
              'paragrafta (1, 2, 3... diye ve eser·bölüm adıyla belirginleştirerek) sun.\n'
              '- Her maddede o bölümün kalbindeki hakikati ve temsili kuru özetlemeden, canlı hitabet ve duru Türkçeyle aç.\n'
              '- <NURAI_META> içindeki cited_passage_ids dizisine sunduğun tüm pasaj ID\'lerini ekle.';
        }(),
      QueryResponseArchetype.chapterOrWorkStudy =>
        'YANIT_ARKETIPI (ESER / NUMARALI BÖLÜM İNCELEMESİ — SAMİMİ VE KÖKLÜ ÜSLUP):\n'
            '- Kullanıcı belirli bir Risale-i Nur eserini veya numaralı bölümü/mektubu/sözü soruyor. Yapay teselli girişi YAPMA.\n'
            '- Bölümün adını doğal biçimde anarak doğrudan meselenin kalbine gir; Üstad\'a organik biçimde atıfta '
            'bulunarak mekanik tekrarlara düşmeden o bölümdeki hakikati, temsili ve mantık örgüsünü 2 ila 3 akıcı paragrafta aç.',
      QueryResponseArchetype.passageClarification => () {
          final termFocus = (request.clarificationTargetTerm != null &&
                  request.clarificationTargetTerm!.trim().isNotEmpty)
              ? ' Özellikle "${request.clarificationTargetTerm!.trim()}" ifadesini/kısmını merkeze al.'
              : '';
          return 'YANIT_ARKETIPI (ANLAŞILMAYAN YERİ AÇIKLAMA / SADELEŞTİRME):\n'
              '- Kullanıcı pasajda anlamadığı veya sadeleştirilmesini istediği bir yeri sordu.$termFocus Yapay teselli veya övgü cümlesiyle vakit kaybetme.\n'
              '- İlk cümlede doğrudan o ifadeyi, temsili veya pasajı ele al; varsa SOZLUK_ISTILAHLAR anlamlarına sadık kalarak '
              'sözü sıcak, samimi ve herkesin bir çırpıda anlayacağı berrak günlük Türkçeyle adım adım çöz.';
        }(),
      QueryResponseArchetype.conceptInquiry =>
        'YANIT_ARKETIPI (KAVRAM VE ÜSTAD\'IN DÜŞÜNCESİ SOHBETİ — YAKIN DOST DİLİ):\n'
            '- Kullanıcı bir kavramı, hakikati veya doğrudan Bediüzzaman Said Nursî Hazretleri\'nin bu konudaki '
            'düşüncesini soruyor. İçten "sen" dili kullan; soğuk "Metne göre / Pasajda" raporlaması, kuru '
            'madde listesi veya sözlük dökümü YAPMA.\n'
            '- Önce bu sorunun insanı neden düşündürdüğünü sıcak ve doğal 1–2 cümleyle karşıla; ardından '
            'Üstad\'ın / Bediüzzaman Said Nursî Hazretleri\'nin IZINLI_PASAJLAR\'daki bakış açısını (uygun '
            'düştüğünde yalnızca pasajlarda gerçekten geçen eser adını doğal anarak) 1 ila 2 akıcı, zengin '
            'paragrafta anlat. Varsa doğrulanmış SOZLUK_ISTILAHLAR anlamlarını duru Türkçeyle metnin içine yedir.\n'
            '- Son paragrafta, kullanıcının tam olarak sorduğu soru ve anlattığın cevapla doğrudan bağlantılı '
            'şekilde bu hakikati günlük hayata taşıyan çok küçük, somut bir adım ve gönlü ferahlatan sıcak '
            'bir kapanış cümlesi bırak.',
      QueryResponseArchetype.emotionalCompanion =>
        'YANIT_ARKETIPI (KALPTEN KALBE TESELLİ — YAKIN DOST DİLİ):\n'
            '- Kullanıcı iç dünyasından bir yorgunluğu, kaygıyı veya imtihanı paylaşıyor. Samimi "sen" diliyle '
            'şefkatli ve vakur bir dost sıcaklığıyla karşıla.\n'
            '- Soğuk "Pasaj şöyle diyor" üslubu yerine Üstad\'ın IZINLI_PASAJLAR\'daki teselli, temsil ve bakış '
            'açısını kalbe ferahlık verecek şekilde doğal biçimde paylaş.\n'
            '- Ayrı bir kısa kapanış paragrafında, paylaşımınla ve anlattığın hikmetle doğrudan bağlantılı '
            'küçük, umut verici bir günlük hayat adımı ve kalbi rahatlatan bir son cümle bırak.',
    };

    final missingDirectMatchNote = request.hasDirectCorpusMatch
        ? ''
        : 'DOGRUDAN_KAYNAK_UYARISI (KÜLLİYATTA DOĞRUDAN EŞLEŞME BULUNAMADI):\n'
            '- Kullanıcının sorusuna külliyatta doğrudan karşılık gelen bir pasaj bulunamadı; '
            'aşağıdaki pasajlar yalnızca genel hikmet pencereleri olarak seçildi.\n'
            '- Yanıta MUTLAKA ilk cümlede bunu nazik, sıcak ve dürüst bir dille söyleyerek başla '
            '(ör. "Bu konuda Risale-i Nur külliyatında doğrudan bir açıklama yer almıyor; fakat '
            'Üstad\'ın bu meseleye ışık tutabilecek genel bakış açısından kısaca bahsedebilirim.").\n'
            '- Pasajlarda olmayan hiçbir sözü Üstad\'a atfetmeden yalnızca IZINLI_PASAJLAR\'daki '
            'genel prensipleri ölçülü ve sıcak biçimde aktar.\n';

    final openingDirective = buildOpeningVarietyDirective(
      turnCount: request.turnCount,
      userText: request.userText,
      archetype: request.responseArchetype,
      hasDirectCorpusMatch: request.hasDirectCorpusMatch,
    );

    return '$missingDirectMatchNote$followUpNote$archetypeBlock\n$openingDirective';
  }

  /// Rotates opening rhetorical angles across turns and bans stock AI clichés
  /// and repetitive 3rd-person citations so replies sound like living hitabet.
  static String buildOpeningVarietyDirective({
    required int turnCount,
    required String userText,
    required QueryResponseArchetype archetype,
    bool hasDirectCorpusMatch = true,
  }) {
    const bannedCliches =
        'GIRIS_CESITLILIGI_KURALI: Yanıta ASLA "Seni çok iyi anlıyorum", '
        '"Yaşadığın bu süreç", "Harika bir soru", "Mükemmel bir soru", '
        '"Çok güzel bir noktaya değindin", "Elbette, hemen açıklayayım", '
        '"Pasajda şöyle deniyor", "Metne göre" veya "Lügat anlamı" gibi kalıp cümlelerle başlama; '
        '"Ey kardeşim" hitabını da her mesajda tekrarlama.';

    if (!hasDirectCorpusMatch) {
      return '$bannedCliches Bu yanıtta ilk cümleye mutlaka sorunun doğrudan cevabının külliyatta '
          'yer almadığını nazikçe ve samimi bir dille belirterek başla; ardından pasajlardaki ilgili '
          'genel hikmete yumuşakça geç.';
    }

    final variant = (turnCount + _stableTextHash(userText)) % 5;
    final angle = switch (variant) {
      0 =>
        'Bu yanıtta ilk cümleye kullanıcının sorduğu meselenin insanı neden doğal olarak düşündürdüğünü samimi "sen" diliyle karşılayarak başla, sonra yumuşakça "Aslında bu mesele..." diyerek öze geç.',
      1 =>
        'Bu yanıtta ilk cümleye sorunun insana dokunan yönünü sıcak bir dost cümlesiyle karşılayıp pasajın ruhundaki hayatî bir temsil veya pencereye bağlayarak gir.',
      2 =>
        'Bu yanıtta ilk cümleye bu konunun zaman zaman zihni kurcalamasının ne kadar doğal olduğunu samimiyetle ifade ederek başla ve ardından Üstad\'ın zarif bakış açısını aç.',
      3 =>
        'Bu yanıtta ilk cümleye kullanıcının merakını içtenlikle kucaklayan, doğrudan sorunun kalbine dokunan sıcak ve yakın bir sohbet cümlesiyle başla.',
      _ => archetype == QueryResponseArchetype.emotionalCompanion
          ? 'Bu yanıtta ilk cümleye insan kalbinin yükünü hafifleten vakur, şefkatli ve özgün bir dost cümlesiyle gir.'
          : 'Bu yanıtta ilk cümleye sorunun arkasındaki samimi arayışı sıcakça karşılayıp hayatın derin manasına ışık tutarak başla.',
    };

    return '$bannedCliches $angle';
  }

  static int _stableTextHash(String text) {
    var hash = 0x811C9DC5;
    for (final unit in text.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash;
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
