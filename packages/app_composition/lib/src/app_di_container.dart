import 'package:audio_data/audio_data.dart';
import 'package:audio_domain/audio_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
import 'package:feature_learning/feature_learning.dart';
import 'package:get_it/get_it.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:learning_data/learning_data.dart';
import 'package:learning_domain/learning_domain.dart';
import 'package:updater_data/updater_data.dart';
import 'package:updater_domain/updater_domain.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

/// Default no-op notification scheduler used in headless tests and previews.
final class NoOpLocalNotificationScheduler
    implements LocalNotificationSchedulerPort {
  const NoOpLocalNotificationScheduler();

  @override
  Future<void> cancelAll() async {}

  @override
  Future<bool> requestPermission() async => false;

  @override
  Future<void> syncRollingSchedule({
    required NotificationScheduleSettings settings,
    required StreakSnapshot streak,
    required DateTime nowLocal,
    int horizonDays = 14,
  }) async {}
}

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
    LearningProgressPort? learningProgressOverride,
    CuratedQuestionBankPort? curatedQuestionBankOverride,
    LocalNotificationSchedulerPort? notificationSchedulerOverride,
    ClockPort? clockOverride,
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

    final isConversationalEngine =
        inferenceEngine is ConversationalInferenceEnginePort;
    final llmCircuitBreaker = CircuitBreakingGroundedResponder(
      primaryLlmResponder: LocalLlmGroundedResponder(
        engine: inferenceEngine,
        entailmentGate: const ClosedWorldEntailmentGate(),
      ),
      safeFallbackResponder: const EditorCardOnlyResponder(
        defaultReason: 'circuit_breaker_safe_source_mode',
      ),
      maxAcceptableLatencyMs: isConversationalEngine ? 180000 : 8000,
      cooldownDuration:
          isConversationalEngine ? const Duration(seconds: 45) : null,
    );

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
      ..registerSingleton<CircuitBreakingGroundedResponder>(llmCircuitBreaker)
      ..registerSingleton<GroundedResponderPort>(
        llmCircuitBreaker,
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

    registerLearningModule(
      locator: locator,
      learningProgressOverride: learningProgressOverride,
      curatedQuestionBankOverride: curatedQuestionBankOverride,
      notificationSchedulerOverride: notificationSchedulerOverride,
      clockOverride: clockOverride,
    );
  }

  /// Registers the 100% offline RLL learning game ports, use cases, and BLoC.
  static void registerLearningModule({
    required GetIt locator,
    LearningProgressPort? learningProgressOverride,
    CuratedQuestionBankPort? curatedQuestionBankOverride,
    LocalNotificationSchedulerPort? notificationSchedulerOverride,
    ClockPort? clockOverride,
  }) {
    final clock = clockOverride ?? const SystemClock();
    final progress =
        learningProgressOverride ?? SqliteLearningProgressRepository.inMemory();
    final bank = curatedQuestionBankOverride ??
        JsonCuratedQuestionBank.defaultSynthetic();
    final notifier = notificationSchedulerOverride ??
        const NoOpLocalNotificationScheduler();

    locator
      ..registerSingleton<ClockPort>(clock)
      ..registerSingleton<LearningProgressPort>(progress)
      ..registerSingleton<CuratedQuestionBankPort>(bank)
      ..registerSingleton<LocalNotificationSchedulerPort>(notifier)
      ..registerSingleton<StreakCalculator>(const StreakCalculator())
      ..registerSingleton<RecursiveLearningScheduler>(
        const RecursiveLearningScheduler(),
      )
      ..registerSingleton<HybridQuestionPoolBuilder>(
        HybridQuestionPoolBuilder(
          curatedBank: locator<CuratedQuestionBankPort>(),
          corpusRead: locator<CorpusReadPort>(),
          hybridSearch: locator<HybridSearchPort>(),
          situationGraph: locator<SituationGraphPort>(),
          lexiconLookup: locator<LexiconLookupPort>(),
          integrityVerifier: locator<CitationIntegrityVerifier>(),
        ),
      )
      ..registerFactory<GetLearningDashboardUseCase>(
        () => GetLearningDashboardUseCase(
          poolBuilder: locator<HybridQuestionPoolBuilder>(),
          progressPort: locator<LearningProgressPort>(),
          corpusRead: locator<CorpusReadPort>(),
          clock: locator<ClockPort>(),
          streakCalculator: locator<StreakCalculator>(),
        ),
      )
      ..registerFactory<StartLearningSessionUseCase>(
        () => StartLearningSessionUseCase(
          poolBuilder: locator<HybridQuestionPoolBuilder>(),
          progressPort: locator<LearningProgressPort>(),
          clock: locator<ClockPort>(),
          scheduler: locator<RecursiveLearningScheduler>(),
        ),
      )
      ..registerFactory<SubmitAnswerUseCase>(
        () => SubmitAnswerUseCase(
          progressPort: locator<LearningProgressPort>(),
          clock: locator<ClockPort>(),
          scheduler: locator<RecursiveLearningScheduler>(),
        ),
      )
      ..registerFactory<CompleteLearningSessionUseCase>(
        () => CompleteLearningSessionUseCase(
          progressPort: locator<LearningProgressPort>(),
          notificationScheduler: locator<LocalNotificationSchedulerPort>(),
          clock: locator<ClockPort>(),
          streakCalculator: locator<StreakCalculator>(),
        ),
      )
      ..registerFactory<UpdateNotificationSettingsUseCase>(
        () => UpdateNotificationSettingsUseCase(
          progressPort: locator<LearningProgressPort>(),
          notificationScheduler: locator<LocalNotificationSchedulerPort>(),
          clock: locator<ClockPort>(),
          streakCalculator: locator<StreakCalculator>(),
        ),
      )
      ..registerFactory<LearningBloc>(
        () => LearningBloc(
          getDashboard: locator<GetLearningDashboardUseCase>(),
          startSession: locator<StartLearningSessionUseCase>(),
          submitAnswer: locator<SubmitAnswerUseCase>(),
          completeSession: locator<CompleteLearningSessionUseCase>(),
          updateNotificationSettings:
              locator<UpdateNotificationSettingsUseCase>(),
          scheduler: locator<RecursiveLearningScheduler>(),
        ),
      );
  }
}
