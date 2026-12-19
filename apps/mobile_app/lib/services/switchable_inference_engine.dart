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
    implements ConversationalInferenceEnginePort {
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
  List<String>? _cachedChatGptSlugs;

  bool get isCloudProxyActive =>
      _providerController.value.mode == AiProviderMode.localOnDevice &&
      _cloudProxyEngine != null &&
      !(_isLocalReadyProvider?.call() ?? true);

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
        return OpenAiResponsesInferenceAdapter(
          tokenProvider: _resolveFreshChatGptToken,
          targetResolver: _resolveChatGptModelTarget,
          client: _httpClient,
        );
      case AiProviderMode.byokApiKey:
        if (!cfg.isByokConfigured) {
          return _cloudProxyEngine ?? _localEngine;
        }
        return switch (cfg.byokVendor) {
          ByokVendor.gemini => GeminiApiInferenceAdapter(
              apiKey: cfg.byokApiKey,
              model: cfg.effectiveByokModel,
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

  Future<ChatGptModelTarget> _resolveChatGptModelTarget(
    String accessToken,
  ) async {
    final cfg = _providerController.value;
    var catalog = _cachedChatGptSlugs;
    if (catalog == null || catalog.isEmpty) {
      final fetched =
          await _chatGptOAuthService.fetchEligibleModels(accessToken);
      if (fetched.isNotEmpty) {
        catalog = fetched;
        _cachedChatGptSlugs = fetched;
      }
    }
    if (catalog != null && catalog.isNotEmpty) {
      final selected = AiProviderSettings.selectChatGptTargetForTier(
        catalog,
        cfg.modelTier,
      );
      if (cfg.chatGptModel.trim().isEmpty) {
        await _providerController.saveChatGptSession(
          accessToken: accessToken,
          model: selected.modelSlug,
          switchToChatGpt: false,
        );
      }
      return selected;
    }
    return AiProviderSettings.selectChatGptTargetForTier(
      const <String>[],
      cfg.modelTier,
      fallback: cfg.chatGptModel,
    );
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

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) {
    final active = _resolveActiveEngine();
    return active.generateConstrainedJson(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      jsonGrammarSchema: jsonGrammarSchema,
      maxOutputTokens: maxOutputTokens,
    );
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) {
    final active = _resolveActiveEngine();
    if (active is ConversationalInferenceEnginePort) {
      return active.generateConversationalJson(
        systemInstruction: systemInstruction,
        promptPayload: promptPayload,
        maxOutputTokens: maxOutputTokens,
        temperature: temperature,
      );
    }
    // Graceful fallback when local engine only implements strict GBNF LocalInferenceEnginePort.
    return active.generateConstrainedJson(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      jsonGrammarSchema:
          'root ::= "{" ws "\\"reply\\"" ws ":" ws safe-string ws "}"\n'
          'safe-string ::= "\\"" [^"\\\\\\n\\r]{20,650} "\\""\n'
          'ws ::= [ \\t\\n]*\n',
      maxOutputTokens: maxOutputTokens,
    );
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
    final res = await generateConversationalJson(
      systemInstruction:
          'Yalnızca şu geçerli JSON nesnesini döndür: {"ok":true,"message":"Bağlantı başarılı"}',
      promptPayload: 'Bağlantıyı test et.',
      maxOutputTokens: 48,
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
