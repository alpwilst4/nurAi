import 'dart:io';

import 'package:app_composition/app_composition.dart';
import 'package:audio_data/audio_data.dart';
import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:path_provider/path_provider.dart';
import 'package:updater_data/updater_data.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

import 'services/ai_provider_config.dart';
import 'services/app_endpoints_config.dart';
import 'services/chatgpt_oauth_service.dart';
import 'services/edge_worker_http_clients.dart';
import 'services/just_audio_platform_driver.dart';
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
    final switchableEngine = SwitchableInferenceEngine(
      localEngine: baseLocalEngine,
      providerController: providerController,
      chatGptOAuthService: oauthService,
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
    );

    locator
      ..registerSingleton<AppEndpointsConfig>(endpoints)
      ..registerSingleton<AiProviderController>(providerController)
      ..registerSingleton<ChatGptOAuthService>(oauthService)
      ..registerSingleton<SwitchableInferenceEngine>(switchableEngine)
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
    );
  }

  /// Production app startup entrypoint: seeds bundled starter SQLite pack on first run,
  /// opens isolated `user_vault.db`, and binds real native audio/STT/telemetry/AI adapters.
  static Future<GetIt> initializeProduction({
    AppEndpointsConfig? endpointsConfig,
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
    if (!corpusFile.existsSync()) {
      final assetBytes = await rootBundle.load(starterPackAssetPath);
      final tempFile = File('${corpusFile.path}.seed');
      await tempFile.writeAsBytes(
        assetBytes.buffer.asUint8List(
          assetBytes.offsetInBytes,
          assetBytes.lengthInBytes,
        ),
        flush: true,
      );
      await tempFile.rename(corpusFile.path);
    }

    final vaultFile = File(
      '${vaultDir.path}${Platform.pathSeparator}user_vault.db',
    );

    return openDeviceFiles(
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
    );
  }
}
