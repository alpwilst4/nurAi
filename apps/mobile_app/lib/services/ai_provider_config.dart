import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:guidance_domain/guidance_domain.dart';

/// User-selected conversational generation backend.
/// Corpus retrieval, SHA-256 verification, safety triage, and entailment gating
/// ALWAYS execute strictly locally on device regardless of provider mode.
enum AiProviderMode {
  /// Default: 100% offline local Metal / GGUF / LiteRT-LM runtime (0 USD, zero network).
  localOnDevice,

  /// Official OpenAI "Sign in with ChatGPT" OAuth 2.0 + PKCE consumer subscription delegation.
  chatGptOAuth,

  /// Optional user-supplied personal API key (Gemini free tier / OpenAI API / Claude API).
  byokApiKey,
}

enum ByokVendor {
  gemini,
  openAi,
  claude,
}

final class AiProviderSettings {
  const AiProviderSettings({
    this.mode = AiProviderMode.localOnDevice,
    this.byokVendor = ByokVendor.gemini,
    this.byokApiKey = '',
    this.byokModel = '',
    this.openAiOAuthClientId = '',
    this.issuedChatGptClientId = '',
    this.extAgentHostId = '',
    this.chatGptAccessToken = '',
    this.chatGptRefreshToken = '',
    this.chatGptTokenExpiryUtc,
    this.chatGptAccountLabel = '',
    this.chatGptModel = '',
    this.reasoningEffort = ReasoningEffort.medium,
  });

  final AiProviderMode mode;
  final ByokVendor byokVendor;
  final String byokApiKey;
  final String byokModel;
  final String openAiOAuthClientId;
  final String issuedChatGptClientId;
  final String extAgentHostId;
  final String chatGptAccessToken;
  final String chatGptRefreshToken;
  final DateTime? chatGptTokenExpiryUtc;
  final String chatGptAccountLabel;
  final String chatGptModel;
  final ReasoningEffort reasoningEffort;

  static String reasoningEffortLabel(ReasoningEffort effort) {
    return switch (effort) {
      ReasoningEffort.instant => 'Instant',
      ReasoningEffort.medium => 'Medium',
      ReasoningEffort.high => 'High',
      ReasoningEffort.extraHigh => 'Extra High',
    };
  }

  static String reasoningEffortDescriptionTr(ReasoningEffort effort) {
    return switch (effort) {
      ReasoningEffort.instant => 'Hızlı, kısa ve sıcak yanıt',
      ReasoningEffort.medium => 'Dengeli, samimi ve duygusal sohbet (önerilen)',
      ReasoningEffort.high => 'Daha derin empati ve kapsamlı Risale açıklaması',
      ReasoningEffort.extraHigh =>
        'En derin tefekkür, çok yönlü analiz ve uzun soluklu rehberlik',
    };
  }

  /// Returns saved static or dynamically-issued OpenAI OAuth client_id (never `dynamic_agent_client`).
  String get effectiveChatGptClientId {
    final issued = issuedChatGptClientId.trim();
    if (issued.isNotEmpty && issued != 'dynamic_agent_client') return issued;
    final custom = openAiOAuthClientId.trim();
    if (custom.isNotEmpty && custom != 'dynamic_agent_client') return custom;
    return '';
  }

  static String defaultModelFor(ByokVendor vendor) {
    return switch (vendor) {
      ByokVendor.gemini => 'gemini-2.5-flash',
      ByokVendor.openAi => 'gpt-4.1-mini',
      ByokVendor.claude => 'claude-sonnet-4-20250514',
    };
  }

  static String vendorDisplayName(ByokVendor vendor) {
    return switch (vendor) {
      ByokVendor.gemini => 'Google Gemini',
      ByokVendor.openAi => 'OpenAI',
      ByokVendor.claude => 'Anthropic Claude',
    };
  }

  String get effectiveByokModel =>
      byokModel.trim().isNotEmpty ? byokModel.trim() : defaultModelFor(byokVendor);

  String get effectiveChatGptModel =>
      chatGptModel.trim().isNotEmpty ? chatGptModel.trim() : 'gpt-5-mini';

  bool get isChatGptConnected => chatGptAccessToken.trim().isNotEmpty;

  bool get isByokConfigured => byokApiKey.trim().isNotEmpty;

  bool get isCloudActiveAndReady {
    return switch (mode) {
      AiProviderMode.localOnDevice => false,
      AiProviderMode.chatGptOAuth => isChatGptConnected,
      AiProviderMode.byokApiKey => isByokConfigured,
    };
  }

  bool get isChatGptTokenExpired {
    final exp = chatGptTokenExpiryUtc;
    if (exp == null) return false;
    return DateTime.now().toUtc().isAfter(
          exp.subtract(const Duration(minutes: 2)),
        );
  }

  String get statusSubtitleTr {
    return switch (mode) {
      AiProviderMode.localOnDevice =>
        '%100 cihaz içi · Yalnızca doğrulanmış Risale-i Nur kaynakları',
      AiProviderMode.chatGptOAuth => isChatGptConnected
          ? 'ChatGPT hesabı bağlı · Yalnızca doğrulanmış Risale kaynaklarıyla'
          : 'ChatGPT hesabı bağlı değil · Ayarlar\'dan bağlayabilirsin',
      AiProviderMode.byokApiKey => isByokConfigured
          ? '${vendorDisplayName(byokVendor)} bağlı · Yalnızca doğrulanmış Risale kaynaklarıyla'
          : 'API anahtarı girilmedi · Ayarlar\'dan ekleyebilirsin',
    };
  }

  AiProviderSettings copyWith({
    AiProviderMode? mode,
    ByokVendor? byokVendor,
    String? byokApiKey,
    String? byokModel,
    String? openAiOAuthClientId,
    String? issuedChatGptClientId,
    String? extAgentHostId,
    String? chatGptAccessToken,
    String? chatGptRefreshToken,
    DateTime? chatGptTokenExpiryUtc,
    bool clearChatGptExpiry = false,
    String? chatGptAccountLabel,
    String? chatGptModel,
    ReasoningEffort? reasoningEffort,
  }) {
    return AiProviderSettings(
      mode: mode ?? this.mode,
      byokVendor: byokVendor ?? this.byokVendor,
      byokApiKey: byokApiKey ?? this.byokApiKey,
      byokModel: byokModel ?? this.byokModel,
      openAiOAuthClientId: openAiOAuthClientId ?? this.openAiOAuthClientId,
      issuedChatGptClientId:
          issuedChatGptClientId ?? this.issuedChatGptClientId,
      extAgentHostId: extAgentHostId ?? this.extAgentHostId,
      chatGptAccessToken: chatGptAccessToken ?? this.chatGptAccessToken,
      chatGptRefreshToken: chatGptRefreshToken ?? this.chatGptRefreshToken,
      chatGptTokenExpiryUtc: clearChatGptExpiry
          ? null
          : (chatGptTokenExpiryUtc ?? this.chatGptTokenExpiryUtc),
      chatGptAccountLabel: chatGptAccountLabel ?? this.chatGptAccountLabel,
      chatGptModel: chatGptModel ?? this.chatGptModel,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'mode': mode.name,
        'byokVendor': byokVendor.name,
        'byokApiKey': byokApiKey,
        'byokModel': byokModel,
        'openAiOAuthClientId': openAiOAuthClientId,
        'issuedChatGptClientId': issuedChatGptClientId,
        'extAgentHostId': extAgentHostId,
        'chatGptAccessToken': chatGptAccessToken,
        'chatGptRefreshToken': chatGptRefreshToken,
        'chatGptTokenExpiryUtc': chatGptTokenExpiryUtc?.toIso8601String(),
        'chatGptAccountLabel': chatGptAccountLabel,
        'chatGptModel': chatGptModel,
        'reasoningEffort': reasoningEffort.name,
      };

  factory AiProviderSettings.fromJson(
    Map<String, Object?> json, {
    String fallbackOAuthClientId = '',
  }) {
    AiProviderMode parseMode(Object? raw) {
      for (final m in AiProviderMode.values) {
        if (m.name == raw) return m;
      }
      return AiProviderMode.localOnDevice;
    }

    ByokVendor parseVendor(Object? raw) {
      for (final v in ByokVendor.values) {
        if (v.name == raw) return v;
      }
      return ByokVendor.gemini;
    }

    ReasoningEffort parseEffort(Object? raw) {
      for (final e in ReasoningEffort.values) {
        if (e.name == raw) return e;
      }
      return ReasoningEffort.medium;
    }

    final savedClientId = (json['openAiOAuthClientId'] as String?)?.trim() ?? '';
    final issuedRaw = (json['issuedChatGptClientId'] as String?)?.trim() ?? '';
    final expiryRaw = json['chatGptTokenExpiryUtc'] as String?;

    return AiProviderSettings(
      mode: parseMode(json['mode']),
      byokVendor: parseVendor(json['byokVendor']),
      byokApiKey: (json['byokApiKey'] as String?) ?? '',
      byokModel: (json['byokModel'] as String?) ?? '',
      openAiOAuthClientId:
          savedClientId.isNotEmpty ? savedClientId : fallbackOAuthClientId,
      issuedChatGptClientId:
          issuedRaw == 'dynamic_agent_client' ? '' : issuedRaw,
      extAgentHostId: (json['extAgentHostId'] as String?)?.trim() ?? '',
      chatGptAccessToken: (json['chatGptAccessToken'] as String?) ?? '',
      chatGptRefreshToken: (json['chatGptRefreshToken'] as String?) ?? '',
      chatGptTokenExpiryUtc:
          expiryRaw == null ? null : DateTime.tryParse(expiryRaw)?.toUtc(),
      chatGptAccountLabel: (json['chatGptAccountLabel'] as String?) ?? '',
      chatGptModel: (json['chatGptModel'] as String?) ?? '',
      reasoningEffort: parseEffort(json['reasoningEffort']),
    );
  }
}

/// Manages strictly local storage of AI provider preferences and user tokens/API keys.
/// Tokens never leave the user's device except to the user's explicitly selected provider API.
final class AiProviderController extends ValueNotifier<AiProviderSettings> {
  AiProviderController({
    AiProviderSettings initial = const AiProviderSettings(),
    File? storageFile,
  })  : _storageFile = storageFile,
        super(initial);

  final File? _storageFile;

  static Future<AiProviderController> loadFromFile({
    required File storageFile,
    String defaultOpenAiOAuthClientId = '',
  }) async {
    var settings = AiProviderSettings(
      openAiOAuthClientId: defaultOpenAiOAuthClientId,
    );
    if (await storageFile.exists()) {
      try {
        final raw = await storageFile.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) {
          settings = AiProviderSettings.fromJson(
            decoded,
            fallbackOAuthClientId: defaultOpenAiOAuthClientId,
          );
        }
      } catch (_) {
        // Keep safe offline default on corrupted local prefs.
      }
    }
    return AiProviderController(
      initial: settings,
      storageFile: storageFile,
    );
  }

  Future<void> setMode(AiProviderMode mode) async {
    value = value.copyWith(mode: mode);
    await _persist();
  }

  Future<void> setReasoningEffort(ReasoningEffort effort) async {
    value = value.copyWith(reasoningEffort: effort);
    await _persist();
  }

  Future<void> setOpenAiOAuthClientId(String clientId) async {
    value = value.copyWith(openAiOAuthClientId: clientId.trim());
    await _persist();
  }

  /// Generates and persists a stable per-device RFC 4122 UUID (`urn:uuid:...`)
  /// required by OpenAI's Sign in with ChatGPT dynamic local registration.
  Future<String> ensureExtAgentHostId() async {
    final existing = value.extAgentHostId.trim();
    if (existing.isNotEmpty) return existing;

    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int start, int end) => bytes
        .sublist(start, end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final generated =
        'urn:uuid:${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
    value = value.copyWith(extAgentHostId: generated);
    await _persist();
    return generated;
  }

  Future<void> saveChatGptSession({
    required String accessToken,
    String refreshToken = '',
    String issuedClientId = '',
    DateTime? expiresAtUtc,
    String accountLabel = '',
    String? model,
    bool switchToChatGpt = true,
  }) async {
    final cleanIssued = issuedClientId.trim();
    final nextIssued =
        (cleanIssued.isNotEmpty && cleanIssued != 'dynamic_agent_client')
            ? cleanIssued
            : value.issuedChatGptClientId;
    value = value.copyWith(
      mode: switchToChatGpt ? AiProviderMode.chatGptOAuth : value.mode,
      issuedChatGptClientId: nextIssued,
      chatGptAccessToken: accessToken.trim(),
      chatGptRefreshToken: refreshToken.trim().isNotEmpty
          ? refreshToken.trim()
          : value.chatGptRefreshToken,
      chatGptTokenExpiryUtc: expiresAtUtc,
      chatGptAccountLabel: accountLabel.trim().isNotEmpty
          ? accountLabel.trim()
          : value.chatGptAccountLabel,
      chatGptModel: model ?? value.chatGptModel,
    );
    await _persist();
  }

  Future<void> clearIssuedChatGptClientId() async {
    value = value.copyWith(issuedChatGptClientId: '');
    await _persist();
  }

  Future<void> disconnectChatGpt() async {
    value = value.copyWith(
      mode: value.mode == AiProviderMode.chatGptOAuth
          ? AiProviderMode.localOnDevice
          : value.mode,
      chatGptAccessToken: '',
      chatGptRefreshToken: '',
      clearChatGptExpiry: true,
      chatGptAccountLabel: '',
    );
    await _persist();
  }

  Future<void> saveByokConfig({
    required ByokVendor vendor,
    required String apiKey,
    String? model,
    bool switchToByok = true,
  }) async {
    value = value.copyWith(
      mode: switchToByok ? AiProviderMode.byokApiKey : value.mode,
      byokVendor: vendor,
      byokApiKey: apiKey.trim(),
      byokModel: (model ?? '').trim(),
    );
    await _persist();
  }

  Future<void> clearByokKey() async {
    value = value.copyWith(
      mode: value.mode == AiProviderMode.byokApiKey
          ? AiProviderMode.localOnDevice
          : value.mode,
      byokApiKey: '',
    );
    await _persist();
  }

  Future<void> _persist() async {
    final file = _storageFile;
    if (file == null) return;
    try {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(value.toJson()),
        flush: true,
      );
      if (!Platform.isWindows) {
        await Process.run('chmod', <String>['600', tmp.path]);
      }
      await tmp.rename(file.path);
    } catch (_) {
      // Best-effort local persistence.
    }
  }
}
