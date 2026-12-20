import 'package:audio_data/audio_data.dart';
import 'package:audio_domain/audio_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
import 'package:get_it/get_it.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:updater_data/updater_data.dart';
import 'package:updater_domain/updater_domain.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

/// Clean Architecture Composition Root (DIP Wiring via GetIt).
/// Concrete adapters are bound to pure Domain Ports ONLY in this layer.
final class AppDiContainer {
  const AppDiContainer._();

  static void registerGuidanceModule({
    required GetIt locator,
    required LocalInferenceEnginePort inferenceEngine,
    CorpusReadPort? corpusReadOverride,
    HybridSearchPort? hybridSearchOverride,
    SituationGraphPort? situationGraphOverride,
    LexiconLookupPort? lexiconOverride,
    PassageAlignmentPort? alignmentOverride,
    PersonalVaultPort? personalVaultOverride,
    ChatHistoryPort? chatHistoryOverride,
    VaultCryptoPort? vaultCryptoOverride,
    AudioCatalogPort? audioCatalogOverride,
    PlatformAudioDriverPort? audioDriverOverride,
    SyntheticCorpusRepository? corpusOverride,
  }) {
    final fallbackCorpus = corpusOverride ?? SyntheticCorpusRepository();
    final vault =
        personalVaultOverride ?? SqlitePersonalVaultRepository.inMemory();
    final chatHistory = chatHistoryOverride ??
        (vault is ChatHistoryPort
            ? vault as ChatHistoryPort
            : SqlitePersonalVaultRepository.inMemory());
    final vaultCrypto = vaultCryptoOverride ?? AesGcmVaultCrypto();
    final audioCatalog =
        audioCatalogOverride ?? SyntheticAudioCatalogRepository();

    locator
      ..registerSingleton<CitationIntegrityVerifier>(
        const CitationIntegrityVerifier(),
      )
      ..registerSingleton<CorpusReadPort>(corpusReadOverride ?? fallbackCorpus)
      ..registerSingleton<HybridSearchPort>(
        hybridSearchOverride ?? fallbackCorpus,
      )
      ..registerSingleton<SituationGraphPort>(
        situationGraphOverride ?? fallbackCorpus,
      )
      ..registerSingleton<LexiconLookupPort>(lexiconOverride ?? fallbackCorpus)
      ..registerSingleton<PassageAlignmentPort>(
        alignmentOverride ?? fallbackCorpus,
      )
      ..registerSingleton<PersonalVaultPort>(vault)
      ..registerSingleton<ChatHistoryPort>(chatHistory)
      ..registerSingleton<VaultCryptoPort>(vaultCrypto)
      ..registerSingleton<AudioCatalogPort>(audioCatalog)
      ..registerSingleton<AudioPlaybackPort>(
        AudioPlaybackController(
          catalog: audioCatalog,
          driver: audioDriverOverride,
        ),
      )
      ..registerSingleton<SignatureVerifierPort>(Ed25519SignatureVerifier())
      ..registerSingleton<SafetyTriageUseCase>(SafetyTriageUseCase())
      ..registerSingleton<NarrativeThemeExtractorPort>(
        const RuleBasedNarrativeThemeExtractor(),
      )
      ..registerSingleton<ClosedWorldEntailmentGate>(
        const ClosedWorldEntailmentGate(),
      )
      ..registerSingleton<LocalInferenceEnginePort>(inferenceEngine)
      ..registerSingleton<GroundedResponderPort>(
        const EditorCardOnlyResponder(),
        instanceName: 'editorCardOnly',
      )
      ..registerSingleton<GroundedResponderPort>(
        CircuitBreakingGroundedResponder(
          primaryLlmResponder: LocalLlmGroundedResponder(
            engine: locator<LocalInferenceEnginePort>(),
            entailmentGate: locator<ClosedWorldEntailmentGate>(),
          ),
          safeFallbackResponder: const EditorCardOnlyResponder(
            defaultReason: 'circuit_breaker_safe_source_mode',
          ),
          maxAcceptableLatencyMs:
              inferenceEngine is ConversationalInferenceEnginePort
                  ? 180000
                  : 8000,
        ),
        instanceName: 'localLlm',
      )
      ..registerFactory<AnswerNarrativeUseCase>(
        () => AnswerNarrativeUseCase(
          safetyTriage: locator<SafetyTriageUseCase>(),
          situationGraph: locator<SituationGraphPort>(),
          themeExtractor: locator<NarrativeThemeExtractorPort>(),
          hybridSearch: locator<HybridSearchPort>(),
          corpusRead: locator<CorpusReadPort>(),
          lexiconLookup: locator<LexiconLookupPort>(),
          passageAlignment: locator<PassageAlignmentPort>(),
          integrityVerifier: locator<CitationIntegrityVerifier>(),
          editorCardResponder: locator<GroundedResponderPort>(
            instanceName: 'editorCardOnly',
          ),
          localLlmResponder: locator<GroundedResponderPort>(
            instanceName: 'localLlm',
          ),
        ),
      )
      ..registerFactory<GuidanceBloc>(
        () => GuidanceBloc(answerNarrative: locator<AnswerNarrativeUseCase>()),
      );
  }
}
