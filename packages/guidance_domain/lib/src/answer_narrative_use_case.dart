import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

import 'guidance_models.dart';
import 'guidance_ports.dart';
import 'safety_triage_use_case.dart';

/// Main Orchestrator UseCase implementing the 5-stage Closed-World Narrative-to-Risale pipeline
/// with Stateless Re-Grounding and LSP device-tier routing.
final class AnswerNarrativeUseCase {
  const AnswerNarrativeUseCase({
    required SafetyTriageUseCase safetyTriage,
    required SituationGraphPort situationGraph,
    required NarrativeThemeExtractorPort themeExtractor,
    required HybridSearchPort hybridSearch,
    required CitationIntegrityVerifier integrityVerifier,
    required GroundedResponderPort editorCardResponder,
    required GroundedResponderPort localLlmResponder,
    this.minRetrievalScoreThreshold = 0.25,
  })  : _safetyTriage = safetyTriage,
        _situationGraph = situationGraph,
        _themeExtractor = themeExtractor,
        _hybridSearch = hybridSearch,
        _integrityVerifier = integrityVerifier,
        _editorCardResponder = editorCardResponder,
        _localLlmResponder = localLlmResponder;

  final SafetyTriageUseCase _safetyTriage;
  final SituationGraphPort _situationGraph;
  final NarrativeThemeExtractorPort _themeExtractor;
  final HybridSearchPort _hybridSearch;
  final CitationIntegrityVerifier _integrityVerifier;
  final GroundedResponderPort _editorCardResponder;
  final GroundedResponderPort _localLlmResponder;
  final double minRetrievalScoreThreshold;

  Future<Result<GroundedAnswer, DomainFailure>> execute({
    required NarrativeQuery query,
    required DeviceRuntimeStatus deviceStatus,
  }) async {
    // Stage 1: Deterministic Safety Firewall BEFORE any search or LLM execution.
    final triage = _safetyTriage.evaluate(query.userText);
    if (triage.blocksGeneration) {
      return Success<GroundedAnswer, DomainFailure>(
        _buildBoundaryAnswer(triage),
      );
    }

    // Stage 2: Stateless Re-Grounding — extract themes fresh from current user text + safe anchor.
    final themesResult = await _situationGraph.getAllThemes();
    if (themesResult case FailureResult<List<SituationTheme>, DomainFailure>(:final failure)) {
      return FailureResult<GroundedAnswer, DomainFailure>(failure);
    }
    final availableThemes = (themesResult as Success<List<SituationTheme>, DomainFailure>).value;

    final freshThemes = await _themeExtractor.extractThemeCodes(
      userText: query.userText,
      availableThemes: availableThemes,
    );

    final mergedThemes = <String>{
      ...freshThemes,
      if (freshThemes.isEmpty) ...query.anchorThemeCodes,
    }.toList(growable: false);

    // Stage 3: Hybrid local retrieval from signed read-only corpus (strictly Turkish canonical edition).
    final searchResult = await _hybridSearch.searchPassages(
      query: query.userText,
      themeCodes: mergedThemes,
      limit: 5,
      langCode: 'tr',
    );
    if (searchResult case FailureResult<List<VerifiedCitation>, DomainFailure>(:final failure)) {
      return FailureResult<GroundedAnswer, DomainFailure>(failure);
    }
    final rawCitations =
        (searchResult as Success<List<VerifiedCitation>, DomainFailure>).value;

    // Stage 4: SHA-256 Verbatim Integrity Verification on every retrieved passage.
    final verifiedCitations = <VerifiedCitation>[];
    for (final citation in rawCitations) {
      if (citation.retrievalScore < minRetrievalScoreThreshold) continue;
      final check = _integrityVerifier.verifyPassage(citation.passage);
      if (check.isSuccess) {
        verifiedCitations.add(citation);
      }
    }

    if (verifiedCitations.isEmpty) {
      return const Success<GroundedAnswer, DomainFailure>(
        AbstentionAnswer(
          message:
              'Bu anlatım için külliyattan doğrudan ve güvenilir bir dayanak pasajı bulamadım. '
              'Konuyu başka kelimelerle ifade edebilir veya doğrudan kütüphane aramasını kullanabilirsiniz.',
        ),
      );
    }

    // Fetch dual-reviewed editor bridge cards for matched themes.
    final cardsResult = await _situationGraph.getActiveCardsForThemes(mergedThemes);
    final activeCards = cardsResult.fold(
      onSuccess: (cards) => cards.where((c) => !c.isRevoked).toList(growable: false),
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
