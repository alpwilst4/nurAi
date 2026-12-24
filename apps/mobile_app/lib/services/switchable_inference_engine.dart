import 'package:core_domain/core_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;

import 'ai_provider_config.dart';
import 'chatgpt_oauth_service.dart';
import 'cloud_inference_adapters.dart';

/// Dynamic router implementing [ConversationalInferenceEnginePort] that switches live
/// between on-device local inference, official ChatGPT OAuth PKCE, and BYOK APIs
/// whenever the user changes their selection in Settings.
final class SwitchableInferenceEngine
    implements StreamingConversationalInferenceEnginePort {
  SwitchableInferenceEngine({
    required LocalInferenceEnginePort localEngine,
    required AiProviderController providerController,
    ChatGptOAuthService? chatGptOAuthService,
    LocalInferenceEnginePort? cloudProxyEngine,
    bool Function()? isLocalReadyProvider,
    http.Client? httpClient,
  })  : _localEngine = localEngine,
        _providerController = providerController,
        _chatGptOAuthService =
            chatGptOAuthService ?? ChatGptOAuthService(client: httpClient),
        _cloudProxyEngine = cloudProxyEngine,
        _isLocalReadyProvider = isLocalReadyProvider,
        _httpClient = httpClient;

  final LocalInferenceEnginePort _localEngine;
  final AiProviderController _providerController;
  final ChatGptOAuthService _chatGptOAuthService;
  final LocalInferenceEnginePort? _cloudProxyEngine;
  final bool Function()? _isLocalReadyProvider;
  final http.Client? _httpClient;
  String? _cachedChatGptToken;
  List<String>? _cachedChatGptSlugs;
  final Map<String, DateTime> _blockedChatGptSlugsUntil = <String, DateTime>{};
  DateTime? _chatGptDirectBlockedUntil;
  String? _lastFailureMessage;
  AiProviderSettings? _lastFailureConfig;

  /// Latest inference failure message for the active provider configuration, or null
  /// once a call succeeds or provider settings change.
  String? get lastFailureMessage =>
      identical(_lastFailureConfig, _providerController.value)
          ? _lastFailureMessage
          : null;

  Result<String, DomainFailure> _recordOutcome(
    Result<String, DomainFailure> result,
    AiProviderSettings configAtCall,
  ) {
    if (result case FailureResult<String, DomainFailure>(:final failure)) {
      _lastFailureMessage = failure.message;
      _lastFailureConfig = configAtCall;
    } else {
      _lastFailureMessage = null;
      _lastFailureConfig = null;
    }
    return result;
  }

  void _syncChatGptTokenCache(String accessToken) {
    final clean = accessToken.trim();
    if (clean != _cachedChatGptToken) {
      _cachedChatGptToken = clean;
      _cachedChatGptSlugs = null;
      _blockedChatGptSlugsUntil.clear();
      _chatGptDirectBlockedUntil = null;
    }
  }

  Set<String> _activeBlockedSlugs() {
    final now = DateTime.now().toUtc();
    _blockedChatGptSlugsUntil.removeWhere((_, until) => !now.isBefore(until));
    return _blockedChatGptSlugsUntil.keys.toSet();
  }

  static bool _isChatGptPlanOrQuotaFailure(String message) {
    final l = message.toLowerCase();
    return l.contains('http 403') ||
        l.contains('http 404') ||
        l.contains('http 429') ||
        l.contains('http 402') ||
        l.contains('quota') ||
        l.contains('rate_limit') ||
        l.contains('rate limit') ||
        l.contains('usage_limit') ||
        l.contains('limit') ||
        l.contains('model_not_found') ||
        l.contains('unsupported_model') ||
        l.contains('plan') ||
        l.contains('subscription') ||
        l.contains('ineligible') ||
        l.contains('not allowed') ||
        l.contains('access denied');
  }

  bool get isCloudProxyActive =>
      _providerController.value.mode == AiProviderMode.localOnDevice &&
      _cloudProxyEngine != null &&
      !(_isLocalReadyProvider?.call() ?? true);

  /// Silently warms up the managed Cloud Run proxy before the user sends a message.
  Future<void> warmUpIfCloudProxy() async {
    final proxy = _cloudProxyEngine;
    if (isCloudProxyActive && proxy is NurAiCloudProxyInferenceAdapter) {
      await proxy.warmUp();
    }
  }

  OpenAiResponsesInferenceAdapter _buildChatGptAdapter() {
    return OpenAiResponsesInferenceAdapter(
      tokenProvider: _resolveFreshChatGptToken,
      targetResolver: _resolveChatGptModelTarget,
      fallbackTargetResolver: _resolveChatGptStepDownTarget,
      client: _httpClient,
    );
  }

  LocalInferenceEnginePort _resolveActiveEngine() {
    final cfg = _providerController.value;
    switch (cfg.mode) {
      case AiProviderMode.localOnDevice:
        if (_cloudProxyEngine != null &&
            !(_isLocalReadyProvider?.call() ?? true)) {
          return _cloudProxyEngine;
        }
        return _localEngine;
      case AiProviderMode.chatGptOAuth:
        if (!cfg.isChatGptConnected) {
          return _cloudProxyEngine ?? _localEngine;
        }
        return _buildChatGptAdapter();
      case AiProviderMode.byokApiKey:
        if (!cfg.isByokConfigured) {
          return _cloudProxyEngine ?? _localEngine;
        }
        return switch (cfg.byokVendor) {
          ByokVendor.gemini => GeminiApiInferenceAdapter(
              apiKey: cfg.byokApiKey,
              model: cfg.effectiveByokModel,
              targets: cfg.isUsingAutoByokModel
                  ? AiProviderSettings.geminiTargetsForTier(cfg.modelTier)
                  : null,
              client: _httpClient,
            ),
          ByokVendor.openAi => OpenAiCompatibleInferenceAdapter(
              tokenProvider: () async => cfg.byokApiKey,
              model: cfg.effectiveByokModel,
              client: _httpClient,
            ),
          ByokVendor.claude => ClaudeApiInferenceAdapter(
              apiKey: cfg.byokApiKey,
              model: cfg.effectiveByokModel,
              client: _httpClient,
            ),
        };
    }
  }

  Future<List<String>> _ensureChatGptCatalog(String accessToken) async {
    _syncChatGptTokenCache(accessToken);
    final cached = _cachedChatGptSlugs;
    if (cached != null) return cached;

    final cfg = _providerController.value;
    if (cfg.chatGptEligibleModels.isNotEmpty) {
      final persisted = List<String>.from(cfg.chatGptEligibleModels);
      _cachedChatGptSlugs = persisted;
      return persisted;
    }
    if (cfg.chatGptPlanTier == ChatGptPlanCapability.freeBasic) {
      _cachedChatGptSlugs = const <String>[];
      return const <String>[];
    }

    final catalogRes =
        await _chatGptOAuthService.fetchEligibleModelCatalog(accessToken);
    if (catalogRes.slugs.isNotEmpty || catalogRes.isConfirmedRestrictedOrEmpty) {
      _cachedChatGptSlugs = catalogRes.slugs;
      final plan = AiProviderSettings.detectChatGptPlanCapability(
        catalogRes.slugs,
        confirmedEmptyOrRestricted: catalogRes.isConfirmedRestrictedOrEmpty,
      );
      final defaultSlug = catalogRes.slugs.isNotEmpty
          ? AiProviderSettings.selectChatGptSlugForTier(
              catalogRes.slugs,
              ChatModelTier.medium,
            )
          : '';
      await _providerController.updateChatGptCatalog(
        eligibleModels: catalogRes.slugs,
        planTier: plan,
        defaultModel: defaultSlug,
      );
    }
    return catalogRes.slugs;
  }

  Future<ChatGptModelTarget> _resolveChatGptModelTarget(
    String accessToken,
  ) async {
    final cfg = _providerController.value;
    final catalog = await _ensureChatGptCatalog(accessToken);
    final blocked = _activeBlockedSlugs();
    if (catalog.isNotEmpty) {
      final available = catalog
          .where((s) => !blocked.contains(s.trim().toLowerCase()))
          .toList(growable: false);
      if (available.isNotEmpty) {
        return AiProviderSettings.selectChatGptTargetForTier(
          available,
          cfg.modelTier,
        );
      }
      return AiProviderSettings.selectChatGptTargetForTier(
        catalog,
        ChatModelTier.instant,
      );
    }
    final fallbackSlug = cfg.chatGptModel.trim();
    return AiProviderSettings.selectChatGptTargetForTier(
      const <String>[],
      cfg.modelTier,
      fallback: blocked.contains(fallbackSlug.toLowerCase()) ? '' : fallbackSlug,
    );
  }

  Future<ChatGptModelTarget?> _resolveChatGptStepDownTarget(
    String accessToken,
    String failedSlug,
    int statusCode,
    String errorDetail,
  ) async {
    _syncChatGptTokenCache(accessToken);
    final now = DateTime.now().toUtc();
    final cooldown = statusCode == 429
        ? const Duration(minutes: 15)
        : const Duration(hours: 24);
    _blockedChatGptSlugsUntil[failedSlug.trim().toLowerCase()] =
        now.add(cooldown);

    final catalog = _cachedChatGptSlugs ??
        _providerController.value.chatGptEligibleModels;
    final blocked = _activeBlockedSlugs();
    final next = AiProviderSettings.selectChatGptStepDownTarget(
      catalog,
      excludedSlugs: blocked,
    );

    if (next != null) {
      final remaining = catalog
          .where((s) => !blocked.contains(s.trim().toLowerCase()))
          .toList(growable: false);
      final remainingPlan = remaining.isNotEmpty
          ? AiProviderSettings.detectChatGptPlanCapability(remaining)
          : ChatGptPlanCapability.freeBasic;
      if (remainingPlan == ChatGptPlanCapability.freeBasic &&
          _providerController.value.chatGptPlanTier !=
              ChatGptPlanCapability.freeBasic) {
        await _providerController.updateChatGptCatalog(
          eligibleModels: catalog,
          planTier: ChatGptPlanCapability.freeBasic,
          defaultModel: next.modelSlug,
        );
      }
    }
    return next;
  }

  Future<Result<String, DomainFailure>> _runChatGptWithFallback(
    Future<Result<String, DomainFailure>> Function(
      LocalInferenceEnginePort engine,
    ) invoke, {
    bool Function()? canRetryFallback,
  }) async {
    final token = (await _resolveFreshChatGptToken())?.trim() ?? '';
    if (token.isEmpty) {
      return invoke(_cloudProxyEngine ?? _localEngine);
    }

    final preCfg = _providerController.value;
    if (preCfg.chatGptEligibleModels.isEmpty &&
        preCfg.chatGptModel.trim().isEmpty &&
        preCfg.chatGptPlanTier == ChatGptPlanCapability.unknown) {
      await _ensureChatGptCatalog(token);
    }
    final updatedCfg = _providerController.value;

    // 1. Free-plan hybrid High: route High tier through NurAI Bulut when configured.
    if (updatedCfg.modelTier == ChatModelTier.high &&
        updatedCfg.chatGptPlanTier == ChatGptPlanCapability.freeBasic &&
        _cloudProxyEngine != null) {
      final proxyRes = await invoke(_cloudProxyEngine);
      if (proxyRes.isSuccess) return proxyRes;
      if (canRetryFallback != null && !canRetryFallback()) return proxyRes;
    }

    // 2. Active direct cooldown after plan/quota rejection: skip failing call cleanly.
    final blockedUntil = _chatGptDirectBlockedUntil;
    if (blockedUntil != null &&
        DateTime.now().toUtc().isBefore(blockedUntil) &&
        _cloudProxyEngine != null) {
      final proxyRes = await invoke(_cloudProxyEngine);
      if (proxyRes.isSuccess) return proxyRes;
      if (canRetryFallback != null && !canRetryFallback()) return proxyRes;
    }

    // 3. Call ChatGPT OAuth (with internal step-down); auto-fallback on plan/quota failure.
    final chatRes = await invoke(_buildChatGptAdapter());
    if (chatRes.isSuccess) return chatRes;
    if (canRetryFallback != null && !canRetryFallback()) return chatRes;

    if (chatRes case FailureResult<String, DomainFailure>(:final failure)) {
      if (_isChatGptPlanOrQuotaFailure(failure.message)) {
        _chatGptDirectBlockedUntil =
            DateTime.now().toUtc().add(const Duration(minutes: 15));
        if (updatedCfg.chatGptPlanTier != ChatGptPlanCapability.freeBasic) {
          await _providerController.updateChatGptCatalog(
            eligibleModels: _cachedChatGptSlugs ?? updatedCfg.chatGptEligibleModels,
            planTier: ChatGptPlanCapability.freeBasic,
          );
        }
        if (_cloudProxyEngine != null) {
          return invoke(_cloudProxyEngine);
        }
        if (_isLocalReadyProvider?.call() == true) {
          return invoke(_localEngine);
        }
      }
    }
    return chatRes;
  }

  Future<String?> _resolveFreshChatGptToken() async {
    final cfg = _providerController.value;
    if (!cfg.isChatGptConnected) return null;
    if (!cfg.isChatGptTokenExpired) return cfg.chatGptAccessToken;
    final clientId = cfg.effectiveChatGptClientId;
    if (cfg.chatGptRefreshToken.trim().isEmpty || clientId.isEmpty) {
      return cfg.chatGptAccessToken;
    }

    final refreshed = await _chatGptOAuthService.refreshAccessToken(
      clientId: clientId,
      refreshToken: cfg.chatGptRefreshToken,
    );
    if (refreshed case Success<ChatGptOAuthSession, DomainFailure>(:final value)) {
      await _providerController.saveChatGptSession(
        accessToken: value.accessToken,
        refreshToken: value.refreshToken,
        issuedClientId: value.issuedClientId,
        expiresAtUtc: value.expiresAtUtc,
        accountLabel: value.accountLabel,
        switchToChatGpt: false,
      );
      return value.accessToken;
    }
    return cfg.chatGptAccessToken;
  }

  Future<Result<String, DomainFailure>> _invokeConstrained(
    LocalInferenceEnginePort engine, {
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) {
    return engine.generateConstrainedJson(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      jsonGrammarSchema: jsonGrammarSchema,
      maxOutputTokens: maxOutputTokens,
    );
  }

  Future<Result<String, DomainFailure>> _invokeConversational(
    LocalInferenceEnginePort engine, {
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    required double temperature,
  }) {
    if (engine is ConversationalInferenceEnginePort) {
      return engine.generateConversationalJson(
        systemInstruction: systemInstruction,
        promptPayload: promptPayload,
        maxOutputTokens: maxOutputTokens,
        temperature: temperature,
      );
    }
    // Graceful fallback when local engine only implements strict GBNF LocalInferenceEnginePort.
    return engine.generateConstrainedJson(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      jsonGrammarSchema:
          'root ::= "{" ws "\\"reply\\"" ws ":" ws safe-string ws "}"\n'
          'safe-string ::= "\\"" [^"\\\\\\n\\r]{20,650} "\\""\n'
          'ws ::= [ \\t\\n]*\n',
      maxOutputTokens: maxOutputTokens,
    );
  }

  Future<Result<String, DomainFailure>> _invokeConversationalStream(
    LocalInferenceEnginePort engine, {
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    required double temperature,
    required void Function(String rawDelta) onRawDelta,
  }) {
    if (engine is StreamingConversationalInferenceEnginePort) {
      return engine.generateConversationalJsonStream(
        systemInstruction: systemInstruction,
        promptPayload: promptPayload,
        maxOutputTokens: maxOutputTokens,
        temperature: temperature,
        onRawDelta: onRawDelta,
      );
    }
    return _invokeConversational(
      engine,
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      maxOutputTokens: maxOutputTokens,
      temperature: temperature,
    );
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  }) async {
    var emittedAnyDelta = false;
    void trackedOnRawDelta(String delta) {
      if (delta.isNotEmpty) {
        emittedAnyDelta = true;
      }
      onRawDelta(delta);
    }

    final cfg = _providerController.value;
    final Result<String, DomainFailure> res;
    if (cfg.mode == AiProviderMode.chatGptOAuth && cfg.isChatGptConnected) {
      res = await _runChatGptWithFallback(
        (engine) => _invokeConversationalStream(
          engine,
          systemInstruction: systemInstruction,
          promptPayload: promptPayload,
          maxOutputTokens: maxOutputTokens,
          temperature: temperature,
          onRawDelta: trackedOnRawDelta,
        ),
        canRetryFallback: () => !emittedAnyDelta,
      );
    } else {
      res = await _invokeConversationalStream(
        _resolveActiveEngine(),
        systemInstruction: systemInstruction,
        promptPayload: promptPayload,
        maxOutputTokens: maxOutputTokens,
        temperature: temperature,
        onRawDelta: trackedOnRawDelta,
      );
    }
    return _recordOutcome(res, cfg);
  }

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    final cfg = _providerController.value;
    final Result<String, DomainFailure> res;
    if (cfg.mode == AiProviderMode.chatGptOAuth && cfg.isChatGptConnected) {
      res = await _runChatGptWithFallback(
        (engine) => _invokeConstrained(
          engine,
          systemInstruction: systemInstruction,
          promptPayload: promptPayload,
          jsonGrammarSchema: jsonGrammarSchema,
          maxOutputTokens: maxOutputTokens,
        ),
      );
    } else {
      res = await _invokeConstrained(
        _resolveActiveEngine(),
        systemInstruction: systemInstruction,
        promptPayload: promptPayload,
        jsonGrammarSchema: jsonGrammarSchema,
        maxOutputTokens: maxOutputTokens,
      );
    }
    return _recordOutcome(res, cfg);
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async {
    final cfg = _providerController.value;
    final Result<String, DomainFailure> res;
    if (cfg.mode == AiProviderMode.chatGptOAuth && cfg.isChatGptConnected) {
      res = await _runChatGptWithFallback(
        (engine) => _invokeConversational(
          engine,
          systemInstruction: systemInstruction,
          promptPayload: promptPayload,
          maxOutputTokens: maxOutputTokens,
          temperature: temperature,
        ),
      );
    } else {
      res = await _invokeConversational(
        _resolveActiveEngine(),
        systemInstruction: systemInstruction,
        promptPayload: promptPayload,
        maxOutputTokens: maxOutputTokens,
        temperature: temperature,
      );
    }
    return _recordOutcome(res, cfg);
  }

  /// Lightweight connection test for the Settings "Bağlantıyı Test Et" button.
  Future<Result<String, DomainFailure>> testActiveConnection() async {
    final cfg = _providerController.value;
    if (cfg.mode == AiProviderMode.chatGptOAuth && !cfg.isChatGptConnected) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure(
          'ChatGPT hesabı bağlı değil. Şu an cihaz içi model aktif; ChatGPT kullanmak için önce giriş yap.',
        ),
      );
    }
    if (cfg.mode == AiProviderMode.byokApiKey && !cfg.isByokConfigured) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure(
          'API anahtarı girilmedi. Şu an cihaz içi model aktif; bulut kullanmak için önce anahtar kaydet.',
        ),
      );
    }
    if (cfg.mode == AiProviderMode.chatGptOAuth && cfg.isChatGptConnected) {
      final res = await _buildChatGptAdapter().generateConversationalJson(
        systemInstruction:
            'Yalnızca şu geçerli JSON nesnesini döndür: {"ok":true,"message":"Bağlantı başarılı"}',
        promptPayload: 'Bağlantıyı test et.',
        maxOutputTokens: 48,
        temperature: 0.0,
      );
      return res.fold(
        onSuccess: (_) {
          if (_providerController.value.chatGptPlanTier ==
              ChatGptPlanCapability.freeBasic) {
            return Success<String, DomainFailure>(
              _cloudProxyEngine != null
                  ? 'Bağlantı başarılı! Ücretsiz/temel ChatGPT planı aktif (High modunda veya limit aşımında NurAI Bulut yedeği otomatik devreye girer).'
                  : 'Bağlantı başarılı! Ücretsiz/temel ChatGPT modeli yanıt verdi.',
            );
          }
          return const Success<String, DomainFailure>(
            'Bağlantı başarılı! Seçili sohbet motoru yanıt verdi.',
          );
        },
        onFailure: (f) {
          if (_isChatGptPlanOrQuotaFailure(f.message) &&
              _cloudProxyEngine != null) {
            return FailureResult<String, DomainFailure>(
              InferenceUnavailableFailure(
                'ChatGPT ücretsiz hesap erişimi/limiti şu an kısıtlı (${f.message}). Merak etme: Sohbetlerde NurAI Bulut yedeği otomatik devreye girecektir.',
              ),
            );
          }
          return FailureResult<String, DomainFailure>(f);
        },
      );
    }
    final res = await generateConversationalJson(
      systemInstruction:
          'Yalnızca şu geçerli JSON nesnesini döndür: {"ok":true,"message":"Bağlantı başarılı"}',
      promptPayload: 'Bağlantıyı test et.',
      maxOutputTokens: 128,
      temperature: 0.0,
    );
    return res.fold(
      onSuccess: (_) => const Success<String, DomainFailure>(
        'Bağlantı başarılı! Seçili sohbet motoru yanıt verdi.',
      ),
      onFailure: FailureResult<String, DomainFailure>.new,
    );
  }
}
