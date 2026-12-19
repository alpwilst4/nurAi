import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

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
    this.chatGptAccessToken = '',
    this.chatGptRefreshToken = '',
    this.chatGptTokenExpiryUtc,
    this.chatGptAccountLabel = '',
    this.chatGptModel = 'gpt-4.1-mini',
  });

  final AiProviderMode mode;
  final ByokVendor byokVendor;
  final String byokApiKey;
  final String byokModel;
  final String openAiOAuthClientId;
  final String chatGptAccessToken;
  final String chatGptRefreshToken;
  final DateTime? chatGptTokenExpiryUtc;
  final String chatGptAccountLabel;
  final String chatGptModel;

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
      chatGptModel.trim().isNotEmpty ? chatGptModel.trim() : 'gpt-4.1-mini';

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
    String? chatGptAccessToken,
    String? chatGptRefreshToken,
    DateTime? chatGptTokenExpiryUtc,
    bool clearChatGptExpiry = false,
    String? chatGptAccountLabel,
    String? chatGptModel,
  }) {
    return AiProviderSettings(
      mode: mode ?? this.mode,
      byokVendor: byokVendor ?? this.byokVendor,
      byokApiKey: byokApiKey ?? this.byokApiKey,
      byokModel: byokModel ?? this.byokModel,
      openAiOAuthClientId: openAiOAuthClientId ?? this.openAiOAuthClientId,
      chatGptAccessToken: chatGptAccessToken ?? this.chatGptAccessToken,
      chatGptRefreshToken: chatGptRefreshToken ?? this.chatGptRefreshToken,
      chatGptTokenExpiryUtc: clearChatGptExpiry
          ? null
          : (chatGptTokenExpiryUtc ?? this.chatGptTokenExpiryUtc),
      chatGptAccountLabel: chatGptAccountLabel ?? this.chatGptAccountLabel,
      chatGptModel: chatGptModel ?? this.chatGptModel,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'mode': mode.name,
        'byokVendor': byokVendor.name,
        'byokApiKey': byokApiKey,
        'byokModel': byokModel,
        'openAiOAuthClientId': openAiOAuthClientId,
        'chatGptAccessToken': chatGptAccessToken,
        'chatGptRefreshToken': chatGptRefreshToken,
        'chatGptTokenExpiryUtc': chatGptTokenExpiryUtc?.toIso8601String(),
        'chatGptAccountLabel': chatGptAccountLabel,
        'chatGptModel': chatGptModel,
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

    final savedClientId = (json['openAiOAuthClientId'] as String?)?.trim() ?? '';
    final expiryRaw = json['chatGptTokenExpiryUtc'] as String?;

    return AiProviderSettings(
      mode: parseMode(json['mode']),
      byokVendor: parseVendor(json['byokVendor']),
      byokApiKey: (json['byokApiKey'] as String?) ?? '',
      byokModel: (json['byokModel'] as String?) ?? '',
      openAiOAuthClientId:
          savedClientId.isNotEmpty ? savedClientId : fallbackOAuthClientId,
      chatGptAccessToken: (json['chatGptAccessToken'] as String?) ?? '',
      chatGptRefreshToken: (json['chatGptRefreshToken'] as String?) ?? '',
      chatGptTokenExpiryUtc:
          expiryRaw == null ? null : DateTime.tryParse(expiryRaw)?.toUtc(),
      chatGptAccountLabel: (json['chatGptAccountLabel'] as String?) ?? '',
      chatGptModel: (json['chatGptModel'] as String?) ?? 'gpt-4.1-mini',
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

  Future<void> setOpenAiOAuthClientId(String clientId) async {
    value = value.copyWith(openAiOAuthClientId: clientId.trim());
    await _persist();
  }

  Future<void> saveChatGptSession({
    required String accessToken,
    String refreshToken = '',
    DateTime? expiresAtUtc,
    String accountLabel = '',
    String? model,
    bool switchToChatGpt = true,
  }) async {
    value = value.copyWith(
      mode: switchToChatGpt ? AiProviderMode.chatGptOAuth : value.mode,
      chatGptAccessToken: accessToken.trim(),
      chatGptRefreshToken:
          refreshToken.trim().isNotEmpty ? refreshToken.trim() : value.chatGptRefreshToken,
      chatGptTokenExpiryUtc: expiresAtUtc,
      chatGptAccountLabel:
          accountLabel.trim().isNotEmpty ? accountLabel.trim() : value.chatGptAccountLabel,
      chatGptModel: model ?? value.chatGptModel,
    );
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
