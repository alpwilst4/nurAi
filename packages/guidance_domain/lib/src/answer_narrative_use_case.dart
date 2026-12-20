import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

import 'follow_up_intent_classifier.dart';
import 'guidance_models.dart';
import 'guidance_ports.dart';
import 'query_archetype_classifier.dart';
import 'safety_triage_use_case.dart';
import 'social_greeting_responder.dart';
import 'work_and_language_target_detector.dart';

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
    LexiconLookupPort? lexiconLookup,
    PassageAlignmentPort? passageAlignment,
    FollowUpIntentClassifier intentClassifier =
        const FollowUpIntentClassifier(),
    WorkAndLanguageTargetDetector targetDetector =
        const WorkAndLanguageTargetDetector(),
    QueryArchetypeClassifier archetypeClassifier =
        const QueryArchetypeClassifier(),
    SocialGreetingResponder socialGreetingResponder =
        const SocialGreetingResponder(),
    this.minRetrievalScoreThreshold = 0.25,
  })  : _safetyTriage = safetyTriage,
        _situationGraph = situationGraph,
        _themeExtractor = themeExtractor,
        _hybridSearch = hybridSearch,
        _integrityVerifier = integrityVerifier,
        _editorCardResponder = editorCardResponder,
        _localLlmResponder = localLlmResponder,
        _corpusRead = corpusRead,
        _lexiconLookup = lexiconLookup,
        _passageAlignment = passageAlignment,
        _intentClassifier = intentClassifier,
        _targetDetector = targetDetector,
        _archetypeClassifier = archetypeClassifier,
        _socialGreetingResponder = socialGreetingResponder;

  final SafetyTriageUseCase _safetyTriage;
  final SituationGraphPort _situationGraph;
  final NarrativeThemeExtractorPort _themeExtractor;
  final HybridSearchPort _hybridSearch;
  final CitationIntegrityVerifier _integrityVerifier;
  final GroundedResponderPort _editorCardResponder;
  final GroundedResponderPort _localLlmResponder;
  final CorpusReadPort? _corpusRead;
  final LexiconLookupPort? _lexiconLookup;
  final PassageAlignmentPort? _passageAlignment;
  final FollowUpIntentClassifier _intentClassifier;
  final WorkAndLanguageTargetDetector _targetDetector;
  final QueryArchetypeClassifier _archetypeClassifier;
  final SocialGreetingResponder _socialGreetingResponder;
  final double minRetrievalScoreThreshold;

  static const int _defaultRetrievalLimit = 8;

  Future<Result<GroundedAnswer, DomainFailure>> execute({
    required NarrativeQuery query,
    required DeviceRuntimeStatus deviceStatus,
    void Function(String partialReply)? onPartialReply,
  }) async {
    // Stage 1: Deterministic Safety Firewall BEFORE any search or LLM execution.
    final triage = _safetyTriage.evaluate(query.userText);
    if (triage.blocksGeneration) {
      return Success<GroundedAnswer, DomainFailure>(
        _buildBoundaryAnswer(triage),
      );
    }

    // Stage 1.5: Instant zero-latency greeting / social fast-path (< 1 ms, zero DB/LLM).
    if (query.explicitIntent == null) {
      final instantReply = _socialGreetingResponder.tryRespondInstant(
        userText: query.userText,
        turnCount: query.turnCount,
      );
      if (instantReply != null) {
        return Success<GroundedAnswer, DomainFailure>(
          VerifiedBridgeAnswer(
            detectedThemeCodes: const <String>[],
            verifiedCitations: const <VerifiedCitation>[],
            verifiedClaims: const <VerifiedClaim>[],
            editorCards: const <VerifiedBridgeCard>[],
            companionReply: instantReply,
            responseIntent: FollowUpIntent.standard,
            responseArchetype: QueryResponseArchetype.socialGreeting,
          ),
        );
      }
    }

    // Strip any leading greeting ("Selamün aleyküm, 2. Mektup...") strictly for retrieval & detection.
    final strippedText =
        _socialGreetingResponder.stripLeadingGreeting(query.userText);
    final effectiveSearchText =
        strippedText.trim().isNotEmpty ? strippedText : query.userText;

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
      userText: effectiveSearchText,
      availableThemes: availableThemes,
    );

    final rawTarget = _targetDetector.detect(effectiveSearchText);
    final hasExplicitWorkOrChapterPivot =
        rawTarget.workIds.isNotEmpty || rawTarget.chapterFilters.isNotEmpty;

    final isNewTopic = (freshThemes.isNotEmpty &&
            query.anchorThemeCodes.isNotEmpty &&
            !freshThemes.every(query.anchorThemeCodes.contains)) ||
        hasExplicitWorkOrChapterPivot;

    final rawIntent = _intentClassifier.classify(
      userText: effectiveSearchText,
      hasPriorPassages: query.alreadyShownPassageIds.isNotEmpty,
      isNewTopic: isNewTopic,
      explicitIntent: query.explicitIntent,
    );

    final archetypeAnalysis = _archetypeClassifier.analyze(
      userText: effectiveSearchText,
      target: rawTarget,
      followUpIntent: rawIntent,
      freshThemeCodes: freshThemes,
      anchorThemeCodes: query.anchorThemeCodes,
      hasPriorPassages: query.alreadyShownPassageIds.isNotEmpty,
      isNewTopic: isNewTopic,
    );

    final effectiveTarget = await _resolveDeicticTarget(
      query: query,
      baseTarget: rawTarget,
      analysis: archetypeAnalysis,
    );

    // Align follow-up intent tag with specialized archetypes for downstream UI & responders.
    final intent = switch (archetypeAnalysis.archetype) {
      QueryResponseArchetype.passageClarification
          when query.explicitIntent == null &&
              query.alreadyShownPassageIds.isNotEmpty =>
        FollowUpIntent.simplify,
      QueryResponseArchetype.curatedSelection
          when query.explicitIntent == null =>
        FollowUpIntent.standard,
      _ => rawIntent,
    };

    final shouldCarryAnchorThemes = !isNewTopic &&
        archetypeAnalysis.archetype != QueryResponseArchetype.curatedSelection &&
        archetypeAnalysis.archetype != QueryResponseArchetype.chapterOrWorkStudy;

    final mergedThemes = <String>{
      if (archetypeAnalysis.archetype != QueryResponseArchetype.curatedSelection)
        ...freshThemes,
      if (shouldCarryAnchorThemes &&
          (freshThemes.isEmpty || intent != FollowUpIntent.standard))
        ...query.anchorThemeCodes,
    }.toList(growable: false);

    final effectiveAnchorUserText = (isNewTopic ||
            archetypeAnalysis.archetype ==
                QueryResponseArchetype.curatedSelection ||
            archetypeAnalysis.archetype ==
                QueryResponseArchetype.chapterOrWorkStudy)
        ? effectiveSearchText
        : (query.anchorUserText ?? effectiveSearchText);

    // Stage 3 & 4: Archetype + Intent-aware retrieval + SHA-256 Verbatim Integrity Verification.
    final retrievalResult = await _retrieveVerifiedCitations(
      query: query,
      effectiveSearchText: effectiveSearchText,
      intent: intent,
      archetypeAnalysis: archetypeAnalysis,
      effectiveTarget: effectiveTarget,
      mergedThemes: mergedThemes,
      effectiveAnchorUserText: effectiveAnchorUserText,
    );
    if (retrievalResult
        case FailureResult<List<VerifiedCitation>, DomainFailure>(
          :final failure
        )) {
      return FailureResult<GroundedAnswer, DomainFailure>(failure);
    }
    var verifiedCitations =
        (retrievalResult as Success<List<VerifiedCitation>, DomainFailure>)
            .value;
    var effectiveArchetype = archetypeAnalysis.archetype;
    var hasDirectCorpusMatch = true;

    // For broader everyday life/wisdom questions with zero exact keyword hits,
    // gracefully fall back to relaxed scoring and then curated wisdom anchors
    // so the user receives a living Said Nursî hitabet reply rather than a dead abstention.
    if (verifiedCitations.isEmpty &&
        intent == FollowUpIntent.standard &&
        archetypeAnalysis.archetype != QueryResponseArchetype.curatedSelection) {
      hasDirectCorpusMatch = false;
      final softRes = await _searchWithFallback(
        searchQuery: effectiveSearchText,
        themeCodes: mergedThemes,
        limit: 4,
        target: effectiveTarget,
        minScoreOverride: 0.08,
      );
      if (softRes
          case Success<List<VerifiedCitation>, DomainFailure>(:final value)) {
        if (value.isNotEmpty) {
          verifiedCitations = value;
        }
      }

      if (verifiedCitations.isEmpty) {
        final anchorRes = await _hybridSearch.sampleDiversePassages(
          count: 3,
          workIds: effectiveTarget.workIds,
          langCode: effectiveTarget.preferredLangCode,
          excludePassageIds: query.alreadyShownPassageIds.toSet(),
          seed: (query.turnCount * 7919) ^ _stableHash(effectiveSearchText),
        );
        if (anchorRes
            case Success<List<VerifiedCitation>, DomainFailure>(:final value)) {
          final verifiedAnchors =
              _verifySearchHits(value, minScoreOverride: 0.08);
          if (verifiedAnchors.isNotEmpty) {
            verifiedCitations = verifiedAnchors;
          }
        }
      }

      if (verifiedCitations.isNotEmpty &&
          effectiveArchetype != QueryResponseArchetype.emotionalCompanion) {
        effectiveArchetype = QueryResponseArchetype.everydayConversation;
      }
    }

    if (verifiedCitations.isEmpty) {
      if (intent == FollowUpIntent.elaborate ||
          intent == FollowUpIntent.moreSources ||
          archetypeAnalysis.archetype ==
              QueryResponseArchetype.curatedSelection) {
        return const Success<GroundedAnswer, DomainFailure>(
          AbstentionAnswer(
            message:
                'Bu kapsamda gösterilmemiş yeni bir pasaj kalmadı. '
                'Eseri bütün hâlinde okumak için pasajlardaki "Kitapta Aç" düğmesini kullanabilir '
                'veya farklı bir eser ya da kavram sorabilirsiniz.',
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
    // on continuation/follow-up turns (and omitting situation cards on curated anthology requests).
    final activeCards = (mergedThemes.isEmpty ||
            effectiveArchetype == QueryResponseArchetype.curatedSelection)
        ? const <VerifiedBridgeCard>[]
        : (await _situationGraph.getActiveCardsForThemes(mergedThemes)).fold(
            onSuccess: (cards) {
              final shownCardSet = isNewTopic
                  ? const <String>{}
                  : query.alreadyShownCardIds.toSet();
              return cards
                  .where((c) => !c.isRevoked && !shownCardSet.contains(c.cardId))
                  .toList(growable: false);
            },
            onFailure: (_) => const <VerifiedBridgeCard>[],
          );

    final boundaryNotice = triage.externalIdeaRequestDetected
        ? 'Bu uygulama yalnızca Risale-i Nur külliyatından doğrulanmış kaynaklarla yanıt verir; '
            'külliyat dışındaki psikoloji, felsefe veya diğer eserlerden fikir üretmez.'
        : null;

    final glossaryContext = await _hydrateGlossaryContext(
      userText: query.userText,
      verifiedCitations: verifiedCitations,
      archetype: effectiveArchetype,
      intent: intent,
      clarificationTargetTerm: archetypeAnalysis.clarificationTargetTerm,
    );
    final parallelReferences = await _hydrateParallelReferences(
      verifiedCitations: verifiedCitations,
      speedProfile: query.speedProfile,
    );

    final request = GroundedResponseRequest(
      userText: query.userText,
      detectedThemeCodes: mergedThemes,
      verifiedCitations: List<VerifiedCitation>.unmodifiable(verifiedCitations),
      approvedEditorCards: activeCards,
      boundaryNotice: boundaryNotice,
      responseIntent: intent,
      responseArchetype: effectiveArchetype,
      requestedPassageCount: archetypeAnalysis.requestedPassageCount,
      isMixedSelection: archetypeAnalysis.isMixedSelection,
      clarificationTargetTerm: archetypeAnalysis.clarificationTargetTerm,
      turnCount: query.turnCount,
      anchorUserText: effectiveAnchorUserText,
      onPartialReply: onPartialReply,
      glossaryContext: glossaryContext,
      parallelReferenceExcerpts: parallelReferences,
      speedProfile: query.speedProfile,
      hasDirectCorpusMatch: hasDirectCorpusMatch,
    );

    // Stage 5: LSP Device Routing with automatic safe fallback to EditorCardOnlyResponder.
    if (!deviceStatus.canRunLocalLlm) {
      return _editorCardResponder.composeAnswer(request);
    }

    final llmResult = await _localLlmResponder.composeAnswer(request);
    return llmResult.fold(
      onSuccess: Success<GroundedAnswer, DomainFailure>.new,
      onFailure: (_) => _editorCardResponder.composeAnswer(request),
    );
  }

  Future<RetrievalTarget> _resolveDeicticTarget({
    required NarrativeQuery query,
    required RetrievalTarget baseTarget,
    required QueryArchetypeAnalysis analysis,
  }) async {
    if (!analysis.usesDeicticBookScope && !analysis.usesDeicticChapterScope) {
      return baseTarget;
    }
    if (baseTarget.workIds.isNotEmpty &&
        (!analysis.usesDeicticChapterScope ||
            baseTarget.chapterFilters.isNotEmpty)) {
      return baseTarget;
    }
    final corpusRead = _corpusRead;
    if (corpusRead == null) return baseTarget;

    final activePassageId = query.lastTurnPassageIds.isNotEmpty
        ? query.lastTurnPassageIds.first
        : (query.continuationPivotPassageId ??
            (query.alreadyShownPassageIds.isNotEmpty
                ? query.alreadyShownPassageIds.last
                : null));
    if (activePassageId == null) return baseTarget;

    final passageRes = await corpusRead.getPassageById(activePassageId);
    if (passageRes
        case Success<Passage, DomainFailure>(value: final activePassage)) {
      final resolvedWorkIds = baseTarget.workIds.isNotEmpty
          ? baseTarget.workIds
          : <String>{activePassage.workId};
      var resolvedChapters = baseTarget.chapterFilters;
      if (analysis.usesDeicticChapterScope && resolvedChapters.isEmpty) {
        final primarySegment =
            activePassage.chapterPath.split('/').first.trim();
        if (primarySegment.isNotEmpty) {
          resolvedChapters = <String>[primarySegment];
        }
      }
      return RetrievalTarget(
        workIds: Set<String>.unmodifiable(resolvedWorkIds),
        chapterFilters: List<String>.unmodifiable(resolvedChapters),
        preferredLangCode: baseTarget.preferredLangCode,
        explicitOriginalScriptRequested:
            baseTarget.explicitOriginalScriptRequested,
      );
    }
    return baseTarget;
  }

  Future<Result<List<VerifiedCitation>, DomainFailure>>
      _retrieveVerifiedCitations({
    required NarrativeQuery query,
    required String effectiveSearchText,
    required FollowUpIntent intent,
    required QueryArchetypeAnalysis archetypeAnalysis,
    required RetrievalTarget effectiveTarget,
    required List<String> mergedThemes,
    required String effectiveAnchorUserText,
  }) async {
    final excludedSet = query.alreadyShownPassageIds.toSet();
    final pivotId = query.continuationPivotPassageId ??
        (query.lastTurnPassageIds.isNotEmpty
            ? query.lastTurnPassageIds.first
            : (query.alreadyShownPassageIds.isNotEmpty
                ? query.alreadyShownPassageIds.first
                : null));

    // 1. Curated / Mixed Selection mode ("bu kitapta en güzel 3 tane", "karışık 3 tane ver")
    if (archetypeAnalysis.archetype == QueryResponseArchetype.curatedSelection) {
      final count = (archetypeAnalysis.requestedPassageCount ??
              QueryArchetypeClassifier.defaultSelectionCount)
          .clamp(1, QueryArchetypeClassifier.maxSelectionCount);
      final scopedWorkIds = archetypeAnalysis.isMixedSelection
          ? const <String>{}
          : effectiveTarget.workIds;
      final scopedChapters = archetypeAnalysis.isMixedSelection
          ? const <String>[]
          : effectiveTarget.chapterFilters;
      final seed = (query.turnCount * 7919) ^
          (excludedSet.length * 104729) ^
          _stableHash(query.userText);

      final sampleRes = await _hybridSearch.sampleDiversePassages(
        count: count,
        workIds: scopedWorkIds,
        chapterFilters: scopedChapters,
        langCode: effectiveTarget.preferredLangCode,
        excludePassageIds: excludedSet,
        seed: seed,
      );
      if (sampleRes
          case FailureResult<List<VerifiedCitation>, DomainFailure>(
            :final failure
          )) {
        return FailureResult<List<VerifiedCitation>, DomainFailure>(failure);
      }
      var verified = _verifySearchHits(
        (sampleRes as Success<List<VerifiedCitation>, DomainFailure>).value,
      );
      // If language-filtered book had no hits (e.g. Arabic-only work), retry across all languages.
      if (verified.isEmpty && scopedWorkIds.isNotEmpty) {
        final anyLangRes = await _hybridSearch.sampleDiversePassages(
          count: count,
          workIds: scopedWorkIds,
          chapterFilters: scopedChapters,
          langCode: null,
          excludePassageIds: excludedSet,
          seed: seed,
        );
        if (anyLangRes
            case Success<List<VerifiedCitation>, DomainFailure>(:final value)) {
          verified = _verifySearchHits(value);
        }
      }
      return Success<List<VerifiedCitation>, DomainFailure>(verified);
    }

    // 2. Clarification / Simplify mode ("anlamadım", "2. pasajı açar mısın", "buradaki '...' ne demek?")
    if ((archetypeAnalysis.archetype ==
                QueryResponseArchetype.passageClarification ||
            intent == FollowUpIntent.simplify) &&
        _corpusRead != null &&
        query.alreadyShownPassageIds.isNotEmpty) {
      final indexPool = query.lastTurnPassageIds.isNotEmpty
          ? query.lastTurnPassageIds
          : query.alreadyShownPassageIds;
      final refIdx = archetypeAnalysis.referencedPassageIndex;
      final focusedIds = <PassageId>[];

      if (refIdx != null) {
        if (refIdx == -1) {
          focusedIds.add(indexPool.last);
        } else if (refIdx >= 0 && refIdx < indexPool.length) {
          focusedIds.add(indexPool[refIdx]);
        }
      }
      if (focusedIds.isEmpty && pivotId != null) {
        focusedIds.add(pivotId);
        focusedIds.addAll(
          indexPool.where((id) => id != pivotId).take(1),
        );
      }

      if (focusedIds.isNotEmpty) {
        final byIdRes = await _corpusRead.getPassagesByIds(focusedIds);
        if (byIdRes case Success<List<Passage>, DomainFailure>(:final value)) {
          // Preserve requested focus order
          final ordered = <Passage>[
            for (final id in focusedIds)
              ...value.where((p) => p.id == id),
          ];
          final verified = _verifyPassagesAsCitations(ordered, baseScore: 0.95);
          if (verified.isNotEmpty) {
            return Success<List<VerifiedCitation>, DomainFailure>(verified);
          }
        }
      }
    }

    // 3. Elaborate mode: prioritize sequential continuation passages, then top up on the anchor topic.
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

      final remaining = _defaultRetrievalLimit - combined.length;
      if (remaining > 0) {
        final anchorTarget = effectiveTarget.workIds.isNotEmpty ||
                effectiveTarget.chapterFilters.isNotEmpty
            ? effectiveTarget
            : _targetDetector.detect(effectiveAnchorUserText);
        final searchRes = await _searchWithFallback(
          searchQuery: effectiveAnchorUserText,
          themeCodes: mergedThemes,
          limit: remaining,
          target: anchorTarget,
          excludePassageIds: pickedIds,
        );
        if (searchRes
            case Success<List<VerifiedCitation>, DomainFailure>(
              :final value
            )) {
          combined.addAll(value);
        } else if (combined.isEmpty) {
          return searchRes;
        }
      }

      return Success<List<VerifiedCitation>, DomainFailure>(combined);
    }

    // 4. More-sources mode: exclude all previously shown passages and pull unseen passages on the anchor topic.
    if (intent == FollowUpIntent.moreSources) {
      final anchorTarget = effectiveTarget.workIds.isNotEmpty ||
              effectiveTarget.chapterFilters.isNotEmpty
          ? effectiveTarget
          : _targetDetector.detect(effectiveAnchorUserText);
      return _searchWithFallback(
        searchQuery: effectiveAnchorUserText,
        themeCodes: mergedThemes,
        limit: _defaultRetrievalLimit,
        target: anchorTarget,
        excludePassageIds: excludedSet,
      );
    }

    // 5. Standard / Chapter Study / Turn-1 Clarification mode across all 13,197 passages (TR/AR/EN).
    final searchQuery = (archetypeAnalysis.archetype ==
                QueryResponseArchetype.passageClarification &&
            archetypeAnalysis.clarificationTargetTerm != null)
        ? '${archetypeAnalysis.clarificationTargetTerm} $effectiveSearchText'
        : effectiveSearchText;
    return _searchWithFallback(
      searchQuery: searchQuery,
      themeCodes: mergedThemes,
      limit: _defaultRetrievalLimit,
      target: effectiveTarget,
    );
  }

  Future<Result<List<VerifiedCitation>, DomainFailure>> _searchWithFallback({
    required String searchQuery,
    required List<String> themeCodes,
    required int limit,
    required RetrievalTarget target,
    Set<PassageId> excludePassageIds = const <PassageId>{},
    double? minScoreOverride,
  }) async {
    final merged = <VerifiedCitation>[];
    final seenIds = <PassageId>{...excludePassageIds};
    DomainFailure? firstFailure;

    Future<void> runPass({
      required Set<String> workIds,
      required List<String> chapterFilters,
      required String? langCode,
    }) async {
      final needed = limit - merged.length;
      if (needed <= 0) return;
      final res = await _hybridSearch.searchPassages(
        query: searchQuery,
        themeCodes: themeCodes,
        limit: needed,
        langCode: langCode,
        excludePassageIds: seenIds,
        workIds: workIds,
        chapterFilters: chapterFilters,
      );
      if (res
          case FailureResult<List<VerifiedCitation>, DomainFailure>(
            :final failure
          )) {
        firstFailure ??= failure;
        return;
      }
      final verified = _verifySearchHits(
        (res as Success<List<VerifiedCitation>, DomainFailure>).value,
        minScoreOverride: minScoreOverride,
      );
      for (final hit in verified) {
        if (seenIds.add(hit.passage.id)) {
          merged.add(hit);
        }
      }
    }

    final hasChapterTarget = target.chapterFilters.isNotEmpty;

    // Pass 1: Work/Chapter-scoped + preferred language
    await runPass(
      workIds: target.workIds,
      chapterFilters: target.chapterFilters,
      langCode: target.preferredLangCode,
    );

    // When a specific chapter was requested and found in the preferred language
    // (even if that chapter is a single canonical passage like İkinci Mektup),
    // do NOT dilute it with foreign-language editions or other chapters/works!
    if (hasChapterTarget && merged.isNotEmpty) {
      return Success<List<VerifiedCitation>, DomainFailure>(merged);
    }

    // Pass 2: Try all languages for that work/chapter if sparse
    if ((target.workIds.isNotEmpty || hasChapterTarget) &&
        merged.length < (hasChapterTarget ? 1 : 3)) {
      await runPass(
        workIds: target.workIds,
        chapterFilters: target.chapterFilters,
        langCode: null,
      );
    }

    if (hasChapterTarget && merged.isNotEmpty) {
      return Success<List<VerifiedCitation>, DomainFailure>(merged);
    }

    // Pass 3: If still sparse (< 2 hits), widen to full corpus in preferred language
    if ((target.workIds.isNotEmpty || hasChapterTarget) && merged.length < 2) {
      await runPass(
        workIds: const <String>{},
        chapterFilters: const <String>[],
        langCode: target.preferredLangCode,
      );
    }

    // Pass 4: Final fallback across all 13,197 passages (TR/AR/EN)
    if (merged.isEmpty) {
      await runPass(
        workIds: const <String>{},
        chapterFilters: const <String>[],
        langCode: null,
      );
    }

    if (merged.isEmpty && firstFailure != null) {
      return FailureResult<List<VerifiedCitation>, DomainFailure>(firstFailure!);
    }
    return Success<List<VerifiedCitation>, DomainFailure>(merged);
  }

  Future<List<LexiconEntry>> _hydrateGlossaryContext({
    required String userText,
    required List<VerifiedCitation> verifiedCitations,
    required QueryResponseArchetype archetype,
    required FollowUpIntent intent,
    String? clarificationTargetTerm,
  }) async {
    final lookup = _lexiconLookup;
    if (lookup == null) return const <LexiconEntry>[];

    // Hydrate verified lexicon definitions for explicit clarification/simplification
    // turns AND doctrinal concept inquiries (e.g. "Said Nursî'ye göre en büyük günahlar nedir?").
    // Keep chapter/work studies, curated selections, greetings, and everyday chats lean.
    final isExplicitClarification =
        archetype == QueryResponseArchetype.passageClarification ||
            intent == FollowUpIntent.simplify ||
            (clarificationTargetTerm != null &&
                clarificationTargetTerm.trim().isNotEmpty);
    final wantsLexicon = isExplicitClarification ||
        archetype == QueryResponseArchetype.conceptInquiry;
    if (!wantsLexicon) {
      return const <LexiconEntry>[];
    }

    final maxEntries = isExplicitClarification ? 14 : 8;
    final findLimit = isExplicitClarification ? 12 : 8;
    final entriesById = <String, LexiconEntry>{};

    if (clarificationTargetTerm != null &&
        clarificationTargetTerm.trim().isNotEmpty) {
      final directRes = await lookup.lookupTerm(clarificationTargetTerm.trim());
      if (directRes
          case Success<List<LexiconEntry>, DomainFailure>(:final value)) {
        for (final entry in value.take(4)) {
          entriesById[entry.entryId] = entry;
        }
      }
    }

    final combined = StringBuffer(userText);
    for (final c in verifiedCitations.take(4)) {
      combined.write(' ');
      final txt = c.passage.originalText;
      combined.write(txt.length > 900 ? txt.substring(0, 900) : txt);
    }

    final res = await lookup.findTermsInText(
      combined.toString(),
      limit: findLimit,
    );
    if (res case Success<List<LexiconEntry>, DomainFailure>(:final value)) {
      for (final entry in value) {
        if (entriesById.length >= maxEntries) break;
        entriesById.putIfAbsent(entry.entryId, () => entry);
      }
    }
    return List<LexiconEntry>.unmodifiable(entriesById.values);
  }

  static int _stableHash(String text) {
    var hash = 0x811C9DC5;
    for (final unit in text.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash;
  }

  Future<Map<String, AlignedTranslation>> _hydrateParallelReferences({
    required List<VerifiedCitation> verifiedCitations,
    required ResponseSpeedProfile speedProfile,
  }) async {
    final alignment = _passageAlignment;
    if (alignment == null) return const <String, AlignedTranslation>{};

    final maxLookups = switch (speedProfile) {
      ResponseSpeedProfile.instant => 1,
      ResponseSpeedProfile.medium => 2,
      ResponseSpeedProfile.high => 3,
    };

    final references = <String, AlignedTranslation>{};
    for (final c in verifiedCitations.take(maxLookups)) {
      final idValue = c.passage.id.value;
      final isTurkish =
          idValue.startsWith('TR-') || idValue.startsWith('SYN-TR-');
      if (speedProfile == ResponseSpeedProfile.instant && isTurkish) {
        continue;
      }
      final preferredTargetLang = isTurkish ? 'ar' : 'tr';
      final res = await alignment.getHighConfidenceParallelPassages(
        sourcePassageId: c.passage.id,
        targetLangCode: preferredTargetLang,
        minConfidence: 0.90,
      );
      if (res
          case Success<List<AlignedTranslation>, DomainFailure>(:final value)) {
        if (value.isNotEmpty) {
          references[idValue] = value.first;
        }
      }
    }
    return Map<String, AlignedTranslation>.unmodifiable(references);
  }

  List<VerifiedCitation> _verifySearchHits(
    List<VerifiedCitation> raw, {
    double? minScoreOverride,
  }) {
    final threshold = minScoreOverride ?? minRetrievalScoreThreshold;
    final verified = <VerifiedCitation>[];
    for (final citation in raw) {
      if (citation.retrievalScore < threshold) continue;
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
