import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:app_composition/app_composition.dart';
import 'package:audio_data/audio_data.dart';
import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;
import 'package:learning_data/learning_data.dart';
import 'package:learning_domain/learning_domain.dart';
import 'package:path_provider/path_provider.dart';
import 'package:updater_data/updater_data.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

import 'services/ai_provider_config.dart';
import 'services/app_endpoints_config.dart';
import 'services/bubble_tts_service.dart';
import 'services/chatgpt_oauth_service.dart';
import 'services/cloud_inference_adapters.dart';
import 'services/edge_worker_http_clients.dart';
import 'services/just_audio_platform_driver.dart';
import 'services/local_notification_service.dart';
import 'services/loopback_llama_server_engine_adapter.dart';
import 'services/native_device_runtime_bridge.dart';
import 'services/on_device_speech_service.dart';
import 'services/pack_and_model_manager.dart';
import 'services/passage_plain_turkish_explainer.dart';
import 'services/switchable_inference_engine.dart';

/// Default placeholder engine when no 2B/4B weights are downloaded yet.
/// Cleanly signals unavailability so AnswerNarrativeUseCase uses LSP EditorCardOnlyResponder.
final class UninstalledLocalLlmEngine implements LocalInferenceEnginePort {
  const UninstalledLocalLlmEngine();

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    return const FailureResult<String, DomainFailure>(
      InferenceUnavailableFailure(
        'Yerel dil modeli henüz indirilmedi; doğrulanmış kaynak ve editör kartı modu etkin.',
      ),
    );
  }
}

/// Composition bootstrap wiring all Clean Architecture ports via GetIt.
final class MobileBootstrap {
  const MobileBootstrap._();

  static const String starterPackAssetPath =
      'assets/packs/starter_corpus_pack.db';

  static const String curatedQuestionsAssetPath =
      'assets/learning/curated_questions_tr.json';

  /// Optional gitignored full Risale-i Nur corpus pack bundled into standalone APKs.
  static const String bundledFullPackAssetPath =
      'assets/packs/bundled_corpus_pack.db.gz';

  static const int _fullPackUpgradeThresholdBytes = 1024 * 1024;
  static const MethodChannel _deviceRuntimeChannel =
      MethodChannel('com.nurai/device_runtime');

  /// Fast isolated DI container for widget/unit tests and headless previews.
  static GetIt createLocator({
    LocalInferenceEnginePort? inferenceEngine,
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
    DeviceTelemetryPort? telemetryOverride,
    OnDeviceSpeechInputPort? speechInputOverride,
    ZeroPiiFeedbackClientPort? feedbackClientOverride,
    E2eeSyncClientPort? e2eeSyncClientOverride,
    PackAndModelManager? packManagerOverride,
    AiProviderController? aiProviderControllerOverride,
    ChatGptOAuthService? chatGptOAuthServiceOverride,
    AppEndpointsConfig? endpointsConfig,
    LocalInferenceEnginePort? cloudProxyEngineOverride,
    bool Function()? isLocalReadyProvider,
    http.Client? inferenceHttpClientOverride,
    LearningProgressPort? learningProgressOverride,
    CuratedQuestionBankPort? curatedQuestionBankOverride,
    LocalNotificationSchedulerPort? notificationSchedulerOverride,
    BubbleTtsController? bubbleTtsControllerOverride,
    BubbleTtsAudioEnginePort? bubbleTtsEngineOverride,
    Directory? bubbleTtsCacheDirOverride,
    ClockPort? clockOverride,
  }) {
    final locator = GetIt.asNewInstance();
    final endpoints = endpointsConfig ?? const AppEndpointsConfig();
    final telemetry =
        telemetryOverride ?? const MethodChannelDeviceTelemetryBridge();

    final providerController = aiProviderControllerOverride ??
        AiProviderController(
          initial: AiProviderSettings(
            openAiOAuthClientId: endpoints.openAiOAuthClientId,
          ),
        );
    final oauthService =
        chatGptOAuthServiceOverride ?? ChatGptOAuthService();
    final baseLocalEngine =
        inferenceEngine ?? const UninstalledLocalLlmEngine();
    final cloudProxyEngine = cloudProxyEngineOverride ??
        (endpoints.cloudProxyBaseUri == null
            ? null
            : NurAiCloudProxyInferenceAdapter(
                baseUri: endpoints.cloudProxyBaseUri!,
                appToken: endpoints.cloudProxyAppToken,
                tierProvider: () => providerController.value.modelTier,
                deviceIdProvider: providerController.ensureExtAgentHostId,
              ));
    final switchableEngine = SwitchableInferenceEngine(
      localEngine: baseLocalEngine,
      providerController: providerController,
      chatGptOAuthService: oauthService,
      cloudProxyEngine: cloudProxyEngine,
      isLocalReadyProvider: isLocalReadyProvider ??
          () => baseLocalEngine is! UninstalledLocalLlmEngine,
      httpClient: inferenceHttpClientOverride,
    );

    AppDiContainer.registerGuidanceModule(
      locator: locator,
      inferenceEngine: switchableEngine,
      corpusReadOverride: corpusReadOverride,
      hybridSearchOverride: hybridSearchOverride,
      situationGraphOverride: situationGraphOverride,
      lexiconOverride: lexiconOverride,
      alignmentOverride: alignmentOverride,
      personalVaultOverride: personalVaultOverride,
      chatHistoryOverride: chatHistoryOverride,
      vaultCryptoOverride: vaultCryptoOverride,
      audioCatalogOverride: audioCatalogOverride,
      audioDriverOverride: audioDriverOverride,
      learningProgressOverride: learningProgressOverride,
      curatedQuestionBankOverride: curatedQuestionBankOverride,
      notificationSchedulerOverride: notificationSchedulerOverride,
      clockOverride: clockOverride,
    );

    final llmCircuitBreaker = locator<CircuitBreakingGroundedResponder>();
    providerController.addListener(llmCircuitBreaker.resetCircuit);

    final bubbleTtsCacheDir = bubbleTtsCacheDirOverride ??
        Directory(
          '${Directory.systemTemp.path}${Platform.pathSeparator}nurai_bubble_tts',
        );
    final bubbleTtsController = bubbleTtsControllerOverride ??
        BubbleTtsController(
          synthesizer: GeminiBubbleTtsSynthesizer(
            cache: BubbleTtsAudioCache(directory: bubbleTtsCacheDir),
            endpoints: endpoints,
            providerController: providerController,
          ),
          engine: bubbleTtsEngineOverride ?? SimulatedBubbleTtsEngine(),
          kulliyatAudioPort: locator<AudioPlaybackPort>(),
        );

    locator
      ..registerSingleton<AppEndpointsConfig>(endpoints)
      ..registerSingleton<AiProviderController>(providerController)
      ..registerSingleton<ChatGptOAuthService>(oauthService)
      ..registerSingleton<SwitchableInferenceEngine>(switchableEngine)
      ..registerSingleton<BubbleTtsController>(bubbleTtsController)
      ..registerSingleton<PassagePlainTurkishExplainer>(
        PassagePlainTurkishExplainer(
          inferenceEngine: switchableEngine,
          lexiconPort: locator<LexiconLookupPort>(),
        ),
      )
      ..registerSingleton<DeviceTelemetryPort>(telemetry)
      ..registerSingleton<OnDeviceSpeechInputPort>(
        speechInputOverride ?? SpeechToTextOnDeviceService(),
      )
      ..registerSingleton<ZeroPiiFeedbackClientPort>(
        feedbackClientOverride ??
            HttpZeroPiiFeedbackClient(
              feedbackBaseUri: endpoints.feedbackBaseUri,
            ),
      )
      ..registerSingleton<E2eeSyncClientPort>(
        e2eeSyncClientOverride ??
            HttpE2eeSyncClient(syncBaseUri: endpoints.e2eeSyncBaseUri),
      )
      ..registerSingleton<PackAndModelManager>(
        packManagerOverride ??
            PackAndModelManager(
              endpoints: endpoints,
              telemetryPort: telemetry,
              modelsDirectory: Directory(
                '${Directory.systemTemp.path}${Platform.pathSeparator}nurai_models',
              ),
              stagingDirectory: Directory(
                '${Directory.systemTemp.path}${Platform.pathSeparator}nurai_staging',
              ),
              activeCorpusPath: 'in-memory',
              activePackSummary: const InstalledPackSummary(
                packId: 'synthetic-preview',
                manifestVersion: 1,
                langCode: 'tr',
                embeddingRevisions: {'hashed-trigram-int8-v1'},
                sqlitePath: 'in-memory',
                fileSizeBytes: 0,
              ),
            ),
      );

    return locator;
  }

  /// Production factory opening real on-device read-only `corpus_pack.db`
  /// (with FTS5 + INT8 3-way RRF + audio catalog + multilingual alignments)
  /// and physically isolated local `user_vault.db`.
  static Future<GetIt> openDeviceFiles({
    required String corpusSqlitePath,
    required String vaultSqlitePath,
    Directory? modelsDir,
    Directory? stagingDir,
    Directory? audioCacheDir,
    File? localFeedbackQueueFile,
    AppEndpointsConfig? endpointsConfig,
    LocalInferenceEnginePort? inferenceEngine,
    QueryEmbedderPort? queryEmbedder,
    PlatformAudioDriverPort? audioDriverOverride,
    DeviceTelemetryPort? telemetryOverride,
    OnDeviceSpeechInputPort? speechInputOverride,
    CuratedQuestionBankPort? curatedQuestionBankOverride,
    LocalNotificationSchedulerPort? notificationSchedulerOverride,
    BubbleTtsController? bubbleTtsControllerOverride,
  }) async {
    final endpoints = endpointsConfig ?? AppEndpointsConfig.fromEnvironment();
    final telemetry =
        telemetryOverride ?? const MethodChannelDeviceTelemetryBridge();

    // Probe pack metadata & vector revisions first so query embedder matches pack space
    final probeRepo = SqliteCorpusRepository.openReadOnly(corpusSqlitePath);
    final packMeta = probeRepo.readPackMetadata();
    final packRevisions = probeRepo.listInstalledEmbeddingRevisions();
    probeRepo.close();

    final resolvedEmbedder = queryEmbedder ??
        await RevisionMatchedQueryEmbedder.selectForPack(
          packVectorRevisions: packRevisions,
          neuralCandidates: const <NativeSemanticQueryEmbedder>[
            NativeSemanticQueryEmbedder(
              runner: MethodChannelSemanticEmbeddingRunner(),
              modelRevision: 'embeddinggemma-2-int8-256',
              queryPrefix: '',
            ),
            NativeSemanticQueryEmbedder(
              runner: MethodChannelSemanticEmbeddingRunner(),
              modelRevision: 'multilingual-e5-small-int8-256',
              queryPrefix: 'query: ',
            ),
          ],
          fallbackEmbedder: const HashedTrigramInt8Embedder(),
        );

    final corpusRepo = SqliteCorpusRepository.openReadOnly(
      corpusSqlitePath,
      queryEmbedder: resolvedEmbedder,
    );
    final audioRepo = SqliteAudioCatalogRepository.openReadOnly(
      corpusSqlitePath,
    );
    final vaultRepo = SqlitePersonalVaultRepository.openFile(vaultSqlitePath);
    final learningRepo =
        SqliteLearningProgressRepository.openFile(vaultSqlitePath);

    // Preload curated question bank here (rather than lazily inside a widget
    // build) so JSON files > 50 KB do not trigger CachingAssetBundle isolate
    // decoding during frame animations or fake-async widget tests.
    CuratedQuestionBankPort resolvedQuestionBank;
    if (curatedQuestionBankOverride != null) {
      resolvedQuestionBank = curatedQuestionBankOverride;
    } else {
      try {
        final rawJson = await rootBundle.loadString(curatedQuestionsAssetPath);
        resolvedQuestionBank = JsonCuratedQuestionBank.fromJsonString(rawJson);
      } catch (_) {
        resolvedQuestionBank = JsonCuratedQuestionBank.defaultSynthetic();
      }
    }

    final rootDir = File(corpusSqlitePath).parent;
    final resolvedModelsDir = modelsDir ??
        Directory('${rootDir.path}${Platform.pathSeparator}models');
    final resolvedStagingDir = stagingDir ??
        Directory('${rootDir.path}${Platform.pathSeparator}staging');
    final resolvedAudioCacheDir = audioCacheDir ??
        Directory('${rootDir.path}${Platform.pathSeparator}audio_cache');

    final providerPrefsFile = File(
      '${File(vaultSqlitePath).parent.path}${Platform.pathSeparator}ai_provider_prefs.json',
    );
    final providerController = await AiProviderController.loadFromFile(
      storageFile: providerPrefsFile,
      defaultOpenAiOAuthClientId: endpoints.openAiOAuthClientId,
    );

    final autoEngine = inferenceEngine ??
        (endpoints.localLlamaBaseUri != null &&
                LoopbackLlamaServerEngineAdapter.isLoopbackUri(
                  endpoints.localLlamaBaseUri!,
                )
            ? LoopbackLlamaServerEngineAdapter(
                baseUri: endpoints.localLlamaBaseUri!,
                modelNameProvider: () =>
                    AiProviderSettings.localRouterModelIdFor(
                  providerController.value.modelTier,
                ),
              )
            : AutoSelectingLocalInferenceEngine(
                modelsDirectory: resolvedModelsDir,
              ));

    final packFile = File(corpusSqlitePath);
    final packSummary = InstalledPackSummary(
      packId: packMeta['pack_id'] ?? 'tr-starter',
      manifestVersion: int.tryParse(packMeta['manifest_version'] ?? '1') ?? 1,
      langCode: packMeta['lang_code'] ?? 'tr',
      embeddingRevisions: packRevisions,
      sqlitePath: corpusSqlitePath,
      fileSizeBytes: packFile.existsSync() ? packFile.lengthSync() : 0,
    );

    final manifestApiClient = endpoints.manifestBaseUri == null
        ? null
        : ManifestApiClient(
            manifestBaseUri: endpoints.manifestBaseUri!,
            updateGuard: ManifestUpdateGuard(
              signatureVerifier: Ed25519SignatureVerifier(),
            ),
          );

    final packDownloader = ChunkedPackDownloader(
      httpClient: HttpRangeChunkClient(),
      atomicSwapper: AtomicSqlitePackSwapper(
        activeCorpusPath: corpusSqlitePath,
      ),
    );

    final manager = PackAndModelManager(
      endpoints: endpoints,
      telemetryPort: telemetry,
      modelsDirectory: resolvedModelsDir,
      stagingDirectory: resolvedStagingDir,
      activeCorpusPath: corpusSqlitePath,
      activePackSummary: packSummary,
      manifestApiClient: manifestApiClient,
      packDownloader: packDownloader,
    );

    return createLocator(
      endpointsConfig: endpoints,
      inferenceEngine: autoEngine,
      aiProviderControllerOverride: providerController,
      corpusReadOverride: corpusRepo,
      hybridSearchOverride: corpusRepo,
      situationGraphOverride: corpusRepo,
      lexiconOverride: corpusRepo,
      alignmentOverride: corpusRepo,
      audioCatalogOverride: audioRepo,
      audioDriverOverride: audioDriverOverride ??
          JustAudioPlatformDriver(
            audioCacheDir: resolvedAudioCacheDir,
            cdnBaseUri: endpoints.cdnBaseUri,
          ),
      personalVaultOverride: vaultRepo,
      chatHistoryOverride: vaultRepo,
      learningProgressOverride: learningRepo,
      curatedQuestionBankOverride: resolvedQuestionBank,
      notificationSchedulerOverride: notificationSchedulerOverride,
      bubbleTtsControllerOverride: bubbleTtsControllerOverride,
      bubbleTtsEngineOverride:
          bubbleTtsControllerOverride == null ? JustAudioBubbleTtsEngine() : null,
      bubbleTtsCacheDirOverride: Directory(
        '${resolvedAudioCacheDir.path}${Platform.pathSeparator}bubble_tts',
      ),
      telemetryOverride: telemetry,
      speechInputOverride: speechInputOverride,
      feedbackClientOverride: HttpZeroPiiFeedbackClient(
        feedbackBaseUri: endpoints.feedbackBaseUri,
        localQueueFile: localFeedbackQueueFile ??
            File(
              '${rootDir.path}${Platform.pathSeparator}pending_feedback.jsonl',
            ),
      ),
      e2eeSyncClientOverride: HttpE2eeSyncClient(
        syncBaseUri: endpoints.e2eeSyncBaseUri,
      ),
      packManagerOverride: manager,
      isLocalReadyProvider: () =>
          (endpoints.localLlamaBaseUri != null &&
              LoopbackLlamaServerEngineAdapter.isLoopbackUri(
                endpoints.localLlamaBaseUri!,
              )) ||
          manager.isLocalModelReady,
    );
  }

  /// Production app startup entrypoint: seeds bundled starter SQLite pack on first run,
  /// opens isolated `user_vault.db`, and binds real native audio/STT/telemetry/AI adapters.
  static Future<GetIt> initializeProduction({
    AppEndpointsConfig? endpointsConfig,
    void Function()? onOpenLearningTab,
  }) async {
    final supportDir = await getApplicationSupportDirectory();
    final packsDir = Directory(
      '${supportDir.path}${Platform.pathSeparator}packs',
    );
    final vaultDir = Directory(
      '${supportDir.path}${Platform.pathSeparator}vault',
    );
    await packsDir.create(recursive: true);
    await vaultDir.create(recursive: true);

    const localCorpusOverride =
        String.fromEnvironment('NURAI_LOCAL_CORPUS_PATH');
    final overrideFile = localCorpusOverride.trim().isEmpty
        ? null
        : File(localCorpusOverride.trim());
    final corpusFile = (overrideFile != null && overrideFile.existsSync())
        ? overrideFile
        : File(
            '${packsDir.path}${Platform.pathSeparator}corpus_pack.db',
          );
    if (overrideFile == null || !overrideFile.existsSync()) {
      await seedCorpusFromAssetsIfNeeded(corpusFile: corpusFile);
    }

    final vaultFile = File(
      '${vaultDir.path}${Platform.pathSeparator}user_vault.db',
    );

    final notificationService = LocalNotificationService();
    try {
      await notificationService
          .initialize(
            onOpenLearningTab: onOpenLearningTab ?? () {},
          )
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      // Never block app startup on notification initialization.
    }

    final locator = await openDeviceFiles(
      corpusSqlitePath: corpusFile.path,
      vaultSqlitePath: vaultFile.path,
      modelsDir: Directory('${supportDir.path}${Platform.pathSeparator}models'),
      stagingDir: Directory(
        '${supportDir.path}${Platform.pathSeparator}staging',
      ),
      audioCacheDir: Directory(
        '${supportDir.path}${Platform.pathSeparator}audio_cache',
      ),
      localFeedbackQueueFile: File(
        '${vaultDir.path}${Platform.pathSeparator}pending_feedback.jsonl',
      ),
      endpointsConfig: endpointsConfig,
      notificationSchedulerOverride: notificationService,
    );

    // Sync rolling 14-day local notifications asynchronously so startup never waits on IPC.
    unawaited(
      Future<void>(() async {
        try {
          final progress = locator<LearningProgressPort>();
          final clock = locator<ClockPort>();
          final streakCalc = locator<StreakCalculator>();
          final rawStreak = (await progress.loadStreakState()).fold(
            onSuccess: (s) => s,
            onFailure: (_) => StreakSnapshot.empty(),
          );
          final recent = (await progress.loadRecentActivity(days: 7)).fold(
            onSuccess: (items) => items,
            onFailure: (_) => const <DailyActivityRecord>[],
          );
          final evaluated = streakCalc.evaluateCurrentStreak(
            rawStreak,
            clock.nowLocal(),
            recentActivity: recent,
          );
          final settings = (await progress.loadNotificationSettings()).fold(
            onSuccess: (s) => s,
            onFailure: (_) => NotificationScheduleSettings.defaults(),
          );
          await notificationService.syncRollingSchedule(
            settings: settings,
            streak: evaluated,
            nowLocal: clock.nowLocal(),
            horizonDays: 14,
          );
          if (notificationService.launchedFromLearningNotification) {
            notificationService.consumeLaunchFlag();
            onOpenLearningTab?.call();
          }
        } catch (_) {
          // Never block app startup on notification scheduling.
        }
      }),
    );

    return locator;
  }

  /// Streams a gzipped corpus pack asset (via native 64 KB buffer on Android when available,
  /// or Dart `gzip.decoder` fallback) into [corpusFile] atomically, upgrading missing or
  /// tiny `< 1 MB` starter packs while never overwriting an installed full corpus DB.
  @visibleForTesting
  static Future<void> seedCorpusFromAssetsIfNeeded({
    required File corpusFile,
    Future<bool> Function(String assetKey, String destPath)?
        nativeExtractGzip,
    Future<ByteData?> Function(String assetKey)? loadAsset,
  }) async {
    final alreadyExists = corpusFile.existsSync();
    final existingBytes = alreadyExists ? corpusFile.lengthSync() : 0;
    if (alreadyExists && existingBytes >= _fullPackUpgradeThresholdBytes) {
      return;
    }

    await corpusFile.parent.create(recursive: true);

    var extractedFull = false;
    final nativeExtractor = nativeExtractGzip ??
        (String assetKey, String destPath) async {
          try {
            final ok = await _deviceRuntimeChannel.invokeMethod<bool>(
              'extractBundledAsset',
              <String, Object?>{
                'assetKey': assetKey,
                'destPath': destPath,
                'gunzip': true,
              },
            );
            return ok == true;
          } on MissingPluginException {
            return false;
          } on PlatformException {
            return false;
          }
        };

    extractedFull = await nativeExtractor(
          bundledFullPackAssetPath,
          corpusFile.path,
        ) &&
        corpusFile.existsSync() &&
        corpusFile.lengthSync() > existingBytes;

    final assetLoader = loadAsset ??
        (String assetKey) async {
          try {
            return await rootBundle.load(assetKey);
          } catch (_) {
            return null;
          }
        };

    if (!extractedFull) {
      final gzData = await assetLoader(bundledFullPackAssetPath);
      if (gzData != null && gzData.lengthInBytes > 0) {
        final rawBytes = gzData.buffer.asUint8List(
          gzData.offsetInBytes,
          gzData.lengthInBytes,
        );
        await extractGzipBytesToFile(rawBytes, corpusFile);
        extractedFull =
            corpusFile.existsSync() && corpusFile.lengthSync() > 0;
      }
    }

    if (!corpusFile.existsSync()) {
      final starterBytes = await assetLoader(starterPackAssetPath);
      if (starterBytes != null && starterBytes.lengthInBytes > 0) {
        final tempFile = File('${corpusFile.path}.seed');
        await tempFile.writeAsBytes(
          starterBytes.buffer.asUint8List(
            starterBytes.offsetInBytes,
            starterBytes.lengthInBytes,
          ),
          flush: true,
        );
        await tempFile.rename(corpusFile.path);
      }
    }
  }

  /// Atomically decompresses gzip bytes into [targetFile] off the UI isolate
  /// using a temp `.seed` file so large corpus packs never freeze app launch.
  @visibleForTesting
  static Future<void> extractGzipBytesToFile(
    List<int> gzippedBytes,
    File targetFile,
  ) async {
    final payload = gzippedBytes is Uint8List
        ? gzippedBytes
        : Uint8List.fromList(gzippedBytes);
    final destPath = targetFile.path;
    await Isolate.run(() async {
      final dest = File(destPath);
      await dest.parent.create(recursive: true);
      final tempFile = File('$destPath.seed');
      final sink = tempFile.openWrite();
      try {
        await Stream<List<int>>.value(payload)
            .transform(gzip.decoder)
            .pipe(sink);
        if (dest.existsSync()) {
          await dest.delete();
        }
        await tempFile.rename(destPath);
      } catch (_) {
        await sink.close();
        if (tempFile.existsSync()) {
          await tempFile.delete();
        }
        rethrow;
      }
    });
  }
}
