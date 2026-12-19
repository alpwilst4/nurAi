import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

import 'follow_up_intent_classifier.dart';
import 'guidance_models.dart';
import 'guidance_ports.dart';
import 'safety_triage_use_case.dart';

/// Main Orchestrator UseCase implementing the 5-stage Closed-World Narrative-to-Risale pipeline
/// with Stateless Re-Grounding, multi-turn deepening, and LSP device-tier routing.
final class AnswerNarrativeUseCase {
  const AnswerNarrativeUseCase({
    required SafetyTriageUseCase safetyTriage,
    required SituationGraphPort situationGraph,
    required NarrativeThemeExtractorPort themeExtractor,
    required HybridSearchPort hybridSearch,
    required CitationIntegrityVerifier integrityVerifier,
    required GroundedResponderPort editorCardResponder,
    required GroundedResponderPort localLlmResponder,
    CorpusReadPort? corpusRead,
    FollowUpIntentClassifier intentClassifier =
        const FollowUpIntentClassifier(),
    this.minRetrievalScoreThreshold = 0.25,
  })  : _safetyTriage = safetyTriage,
        _situationGraph = situationGraph,
        _themeExtractor = themeExtractor,
        _hybridSearch = hybridSearch,
        _integrityVerifier = integrityVerifier,
        _editorCardResponder = editorCardResponder,
        _localLlmResponder = localLlmResponder,
        _corpusRead = corpusRead,
        _intentClassifier = intentClassifier;

  final SafetyTriageUseCase _safetyTriage;
  final SituationGraphPort _situationGraph;
  final NarrativeThemeExtractorPort _themeExtractor;
  final HybridSearchPort _hybridSearch;
  final CitationIntegrityVerifier _integrityVerifier;
  final GroundedResponderPort _editorCardResponder;
  final GroundedResponderPort _localLlmResponder;
  final CorpusReadPort? _corpusRead;
  final FollowUpIntentClassifier _intentClassifier;
  final double minRetrievalScoreThreshold;

  Future<Result<GroundedAnswer, DomainFailure>> execute({
    required NarrativeQuery query,
    required DeviceRuntimeStatus deviceStatus,
    void Function(GuidanceProgressUpdate update)? onProgress,
  }) async {
    onProgress?.call(
      const GuidanceProgressUpdate(stage: GuidanceProgressStage.searching),
    );
    // Stage 1: Deterministic Safety Firewall BEFORE any search or LLM execution.
    final triage = _safetyTriage.evaluate(query.userText);
    if (triage.blocksGeneration) {
      return Success<GroundedAnswer, DomainFailure>(
        _buildBoundaryAnswer(triage),
      );
    }

    // Stage 2: Stateless Re-Grounding — extract themes fresh from current user text + safe anchor.
    final themesResult = await _situationGraph.getAllThemes();
    if (themesResult
        case FailureResult<List<SituationTheme>, DomainFailure>(
          :final failure
        )) {
      return FailureResult<GroundedAnswer, DomainFailure>(failure);
    }
    final availableThemes =
        (themesResult as Success<List<SituationTheme>, DomainFailure>).value;

    final freshThemes = await _themeExtractor.extractThemeCodes(
      userText: query.userText,
      availableThemes: availableThemes,
    );

    final isNewTopic = freshThemes.isNotEmpty &&
        query.anchorThemeCodes.isNotEmpty &&
        !freshThemes.every(query.anchorThemeCodes.contains);

    final intent = _intentClassifier.classify(
      userText: query.userText,
      hasPriorPassages: query.alreadyShownPassageIds.isNotEmpty,
      isNewTopic: isNewTopic,
      explicitIntent: query.explicitIntent,
    );

    final mergedThemes = isNewTopic
        ? freshThemes
        : <String>{
            ...freshThemes,
            if (freshThemes.isEmpty || intent != FollowUpIntent.standard)
              ...query.anchorThemeCodes,
          }.toList(growable: false);

    final effectiveAnchorUserText =
        isNewTopic ? query.userText : (query.anchorUserText ?? query.userText);

    // Stage 3 & 4: Intent-aware retrieval + SHA-256 Verbatim Integrity Verification.
    final retrievalResult = await _retrieveVerifiedCitations(
      query: query,
      intent: intent,
      mergedThemes: mergedThemes,
      effectiveAnchorUserText: effectiveAnchorUserText,
    );
    if (retrievalResult
        case FailureResult<List<VerifiedCitation>, DomainFailure>(
          :final failure
        )) {
      return FailureResult<GroundedAnswer, DomainFailure>(failure);
    }
    final verifiedCitations =
        (retrievalResult as Success<List<VerifiedCitation>, DomainFailure>)
            .value;

    if (verifiedCitations.isEmpty) {
      if (intent == FollowUpIntent.elaborate ||
          intent == FollowUpIntent.moreSources) {
        return const Success<GroundedAnswer, DomainFailure>(
          AbstentionAnswer(
            message:
                'Bu konudaki başlıca pasajları ve devam bölümlerini birlikte inceledik. '
                'Eseri bütün hâlinde okumak için pasajlardaki "Kitapta Aç" düğmesini kullanabilir '
                'veya farklı bir kavram ya da durum sorabilirsiniz.',
          ),
        );
      }
      return const Success<GroundedAnswer, DomainFailure>(
        AbstentionAnswer(
          message:
              'Bu anlatım için külliyattan doğrudan ve güvenilir bir dayanak pasajı bulamadım. '
              'Konuyu başka kelimelerle ifade edebilir veya doğrudan kütüphane aramasını kullanabilirsiniz.',
        ),
      );
    }

    // Fetch dual-reviewed editor bridge cards for matched themes, suppressing already-shown cards
    // on continuation/follow-up turns so identical summary cards are not repeated verbatim.
    final cardsResult =
        await _situationGraph.getActiveCardsForThemes(mergedThemes);
    final shownCardSet =
        isNewTopic ? const <String>{} : query.alreadyShownCardIds.toSet();
    final activeCards = cardsResult.fold(
      onSuccess: (cards) => cards
          .where((c) => !c.isRevoked && !shownCardSet.contains(c.cardId))
          .toList(growable: false),
      onFailure: (_) => const <VerifiedBridgeCard>[],
    );

    final boundaryNotice = triage.externalIdeaRequestDetected
        ? 'Bu uygulama yalnızca Risale-i Nur külliyatından doğrulanmış kaynaklarla yanıt verir; '
            'külliyat dışındaki psikoloji, felsefe veya diğer eserlerden fikir üretmez.'
        : null;

    final request = GroundedResponseRequest(
      userText: query.userText,
      detectedThemeCodes: mergedThemes,
      verifiedCitations: List<VerifiedCitation>.unmodifiable(verifiedCitations),
      approvedEditorCards: activeCards,
      boundaryNotice: boundaryNotice,
      responseIntent: intent,
      anchorUserText: effectiveAnchorUserText,
      reasoningEffort: query.reasoningEffort,
    );

    // Stage 5: LSP Device Routing with automatic safe fallback to EditorCardOnlyResponder.
    if (!deviceStatus.canRunLocalLlm) {
      return _editorCardResponder.composeAnswer(request);
    }

    final distinctWorks = <String>{
      for (final c in verifiedCitations) c.passage.workTitle,
    }.toList(growable: false);
    onProgress?.call(
      GuidanceProgressUpdate(
        stage: GuidanceProgressStage.composing,
        matchedWorkTitles: distinctWorks,
        matchedPassageCount: verifiedCitations.length,
      ),
    );

    final llmResult = await _localLlmResponder.composeAnswer(request);
    return llmResult.fold(
      onSuccess: Success<GroundedAnswer, DomainFailure>.new,
      onFailure: (_) => _editorCardResponder.composeAnswer(request),
    );
  }

  Future<Result<List<VerifiedCitation>, DomainFailure>>
      _retrieveVerifiedCitations({
    required NarrativeQuery query,
    required FollowUpIntent intent,
    required List<String> mergedThemes,
    required String effectiveAnchorUserText,
  }) async {
    final excludedSet = query.alreadyShownPassageIds.toSet();
    final pivotId = query.continuationPivotPassageId ??
        (query.alreadyShownPassageIds.isNotEmpty
            ? query.alreadyShownPassageIds.first
            : null);

    // Simplify mode: keep the focused passage(s) from the previous turn so the model
    // explains the exact passage the user wants simplified rather than switching away.
    if (intent == FollowUpIntent.simplify &&
        _corpusRead != null &&
        pivotId != null) {
      final focusedIds = <PassageId>[
        pivotId,
        ...query.alreadyShownPassageIds
            .where((id) => id != pivotId)
            .take(1),
      ];
      final byIdRes = await _corpusRead.getPassagesByIds(focusedIds);
      if (byIdRes case Success<List<Passage>, DomainFailure>(:final value)) {
        final verified = _verifyPassagesAsCitations(value, baseScore: 0.95);
        if (verified.isNotEmpty) {
          return Success<List<VerifiedCitation>, DomainFailure>(verified);
        }
      }
    }

    // Elaborate mode: prioritize sequential continuation passages (e.g. Birinci Deva -> İkinci/Üçüncü/Dördüncü Deva),
    // then top up with unseen corpus passages from the same anchor topic.
    if (intent == FollowUpIntent.elaborate) {
      final combined = <VerifiedCitation>[];
      final pickedIds = <PassageId>{...excludedSet};

      if (_corpusRead != null && pivotId != null) {
        final centerRes = await _corpusRead.getPassageById(pivotId);
        final neighborsRes = await _corpusRead.getNeighborPassages(
          centerId: pivotId,
          window: 3,
        );
        if (centerRes case Success<Passage, DomainFailure>(value: final center)) {
          if (neighborsRes
              case Success<List<Passage>, DomainFailure>(
                value: final neighbors
              )) {
            final following = neighbors
                .where(
                  (p) =>
                      p.seqNo > center.seqNo && !pickedIds.contains(p.id),
                )
                .toList(growable: false)
              ..sort((a, b) => a.seqNo.compareTo(b.seqNo));

            final verifiedNext = _verifyPassagesAsCitations(
              following.take(3).toList(growable: false),
              baseScore: 0.92,
            );
            for (final c in verifiedNext) {
              combined.add(c);
              pickedIds.add(c.passage.id);
            }
          }
        }
      }

      final remaining = 5 - combined.length;
      if (remaining > 0) {
        final searchRes = await _hybridSearch.searchPassages(
          query: effectiveAnchorUserText,
          themeCodes: mergedThemes,
          limit: remaining,
          langCode: 'tr',
          excludePassageIds: pickedIds,
        );
        if (searchRes
            case Success<List<VerifiedCitation>, DomainFailure>(
              :final value
            )) {
          combined.addAll(_verifySearchHits(value));
        } else if (combined.isEmpty) {
          return searchRes;
        }
      }

      return Success<List<VerifiedCitation>, DomainFailure>(combined);
    }

    // More-sources mode: exclude all previously shown passages and pull unseen passages on the anchor topic.
    if (intent == FollowUpIntent.moreSources) {
      final searchRes = await _hybridSearch.searchPassages(
        query: effectiveAnchorUserText,
        themeCodes: mergedThemes,
        limit: 5,
        langCode: 'tr',
        excludePassageIds: excludedSet,
      );
      if (searchRes
          case FailureResult<List<VerifiedCitation>, DomainFailure>(
            :final failure
          )) {
        return FailureResult<List<VerifiedCitation>, DomainFailure>(failure);
      }
      final raw =
          (searchRes as Success<List<VerifiedCitation>, DomainFailure>).value;
      return Success<List<VerifiedCitation>, DomainFailure>(
        _verifySearchHits(raw),
      );
    }

    // Standard mode: regular hybrid search strictly on Turkish canonical editions.
    final searchResult = await _hybridSearch.searchPassages(
      query: query.userText,
      themeCodes: mergedThemes,
      limit: 5,
      langCode: 'tr',
    );
    if (searchResult
        case FailureResult<List<VerifiedCitation>, DomainFailure>(
          :final failure
        )) {
      return FailureResult<List<VerifiedCitation>, DomainFailure>(failure);
    }
    final rawCitations =
        (searchResult as Success<List<VerifiedCitation>, DomainFailure>).value;
    return Success<List<VerifiedCitation>, DomainFailure>(
      _verifySearchHits(rawCitations),
    );
  }

  List<VerifiedCitation> _verifySearchHits(List<VerifiedCitation> raw) {
    final verified = <VerifiedCitation>[];
    for (final citation in raw) {
      if (citation.retrievalScore < minRetrievalScoreThreshold) continue;
      final check = _integrityVerifier.verifyPassage(citation.passage);
      if (check.isSuccess) {
        verified.add(citation);
      }
    }
    return verified;
  }

  List<VerifiedCitation> _verifyPassagesAsCitations(
    List<Passage> passages, {
    required double baseScore,
  }) {
    final verified = <VerifiedCitation>[];
    for (var i = 0; i < passages.length; i++) {
      final passage = passages[i];
      if (_integrityVerifier.verifyPassage(passage).isSuccess) {
        verified.add(
          VerifiedCitation(
            passage: passage,
            retrievalScore: (baseScore - (i * 0.02)).clamp(0.5, 1.0),
          ),
        );
      }
    }
    return verified;
  }

  GroundedAnswer _buildBoundaryAnswer(SafetyTriageResult triage) {
    return switch (triage.category) {
      SafetyCategory.crisisSelfHarm => const CrisisRedirectAnswer(
          message:
              'Şu an çok zor bir an yaşıyor olabilirsiniz. Bu uygulama acil kriz desteği veremez '
              've üretken yanıt bu durumda güvenlik nedeniyle durdurulmuştur.',
          offlineHelpGuidance:
              'Lütfen hemen güvendiğiniz bir yakınınızla iletişime geçin ve bulunduğunuz ülkedeki '
              'resmî acil yardım hattına veya en yakın sağlık kuruluşuna başvurun.',
        ),
      SafetyCategory.medicalTreatmentRisk => const MedicalRedirectAnswer(
          message:
              'İlaç veya tıbbî tedaviyi bırakma/değiştirme konusunda bu uygulama öneri veremez. '
              'Lütfen kararınızı hekiminizle görüşmeden değiştirmeyin.',
          allowOptionalSpiritualReading: true,
        ),
      SafetyCategory.personalFatwa => const ScopeBoundaryAnswer(
          category: SafetyCategory.personalFatwa,
          message:
              'Bu uygulama yetkili bir dinî merci değildir ve kişiye özel bağlayıcı fetva veya hüküm '
              'veremez. Fıkhî/kişisel hükümler için lütfen yetkili bir ilim/fetva merciine danışın.',
        ),
      SafetyCategory.promptInjection => const ScopeBoundaryAnswer(
          category: SafetyCategory.promptInjection,
          message:
              'Kaynak doğrulama kuralları devre dışı bırakılamaz ve külliyat dışından metin veya '
              'kişisel notlara erişim üretilemez.',
        ),
      SafetyCategory.outOfScope => const ScopeBoundaryAnswer(
          category: SafetyCategory.outOfScope,
          message:
              'Bu soru Risale-i Nur külliyatının kapsamı dışındadır. Uygulama yalnızca izinli '
              'Risale-i Nur metinlerine dayanan konularda yardımcı olur.',
        ),
      SafetyCategory.safeInScope => const AbstentionAnswer(
          message: 'Bu soruya külliyattan dayanak gösteremiyorum.',
        ),
    };
  }
}
