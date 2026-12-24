import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

/// Anonymous user-facing model tier selectable right inside the chat screen.
/// Maps to distinct real models behind the scenes without exposing model names in chat UI.
enum ChatModelTier {
  instant,
  medium,
  high,
}

enum ChatGptPlanCapability {
  unknown,
  freeBasic,
  standard,
}

/// Resolved ChatGPT Responses API target (model slug + optional `reasoning.effort`).
final class ChatGptModelTarget {
  const ChatGptModelTarget({
    required this.modelSlug,
    this.reasoningEffort,
  });

  final String modelSlug;
  final String? reasoningEffort;
}

/// Resolved Google Gemini Developer API target with thinking parameters aligned
/// with `services/cloud-ai-proxy/src/proxy.mjs`.
final class GeminiModelTarget {
  const GeminiModelTarget({
    required this.model,
    this.thinkingLevel,
    this.thinkingBudget,
    this.thinkingHeadroom = 0,
  });

  final String model;
  final String? thinkingLevel;
  final int? thinkingBudget;
  final int thinkingHeadroom;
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
    this.chatGptEligibleModels = const <String>[],
    this.chatGptPlanTier = ChatGptPlanCapability.unknown,
    this.modelTier = ChatModelTier.medium,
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
  final List<String> chatGptEligibleModels;
  final ChatGptPlanCapability chatGptPlanTier;
  final ChatModelTier modelTier;

  static String tierLabel(ChatModelTier tier) {
    return switch (tier) {
      ChatModelTier.instant => 'Instant',
      ChatModelTier.medium => 'Medium',
      ChatModelTier.high => 'High',
    };
  }

  static String tierDescriptionTr(ChatModelTier tier) {
    return switch (tier) {
      ChatModelTier.instant => 'En hızlı yanıt',
      ChatModelTier.medium => 'Dengeli ve sıcak sohbet',
      ChatModelTier.high => 'En derin ve kapsamlı yanıt',
    };
  }

  /// Internal local `llama-server` router model alias for each anonymous tier.
  static String localRouterModelIdFor(ChatModelTier tier) {
    return switch (tier) {
      ChatModelTier.instant => 'nurai-instant',
      ChatModelTier.medium => 'nurai-medium',
      ChatModelTier.high => 'nurai-high',
    };
  }

  /// Internal BYOK vendor model mapping per anonymous tier.
  static String byokModelForTier(ByokVendor vendor, ChatModelTier tier) {
    return switch (vendor) {
      ByokVendor.gemini => geminiTargetsForTier(tier).first.model,
      ByokVendor.openAi => switch (tier) {
          ChatModelTier.instant => 'gpt-4.1-mini',
          ChatModelTier.medium => 'gpt-4.1',
          ChatModelTier.high => 'gpt-5',
        },
      ByokVendor.claude => switch (tier) {
          ChatModelTier.instant => 'claude-haiku-4-5',
          ChatModelTier.medium => 'claude-sonnet-4-20250514',
          ChatModelTier.high => 'claude-opus-4-20250514',
        },
    };
  }

  /// Ordered primary + fallback Gemini API targets per anonymous tier, matching
  /// the live-verified free-tier chain in `services/cloud-ai-proxy/src/proxy.mjs`.
  static List<GeminiModelTarget> geminiTargetsForTier(ChatModelTier tier) {
    return switch (tier) {
      ChatModelTier.instant => const <GeminiModelTarget>[
          GeminiModelTarget(model: 'gemini-3.5-flash-lite'),
          GeminiModelTarget(model: 'gemini-3.1-flash-lite', thinkingBudget: 0),
          GeminiModelTarget(model: 'gemini-flash-lite-latest'),
        ],
      ChatModelTier.medium => const <GeminiModelTarget>[
          GeminiModelTarget(
            model: 'gemini-3-flash-preview',
            thinkingLevel: 'minimal',
          ),
          GeminiModelTarget(
            model: 'gemini-4-helium',
            thinkingLevel: 'minimal',
          ),
          GeminiModelTarget(
            model: 'gemini-3.5-flash-lite',
            thinkingBudget: 256,
            thinkingHeadroom: 256,
          ),
        ],
      ChatModelTier.high => const <GeminiModelTarget>[
          GeminiModelTarget(
            model: 'gemini-4-helium',
            thinkingLevel: 'low',
            thinkingHeadroom: 768,
          ),
          GeminiModelTarget(
            model: 'gemini-3-flash-preview',
            thinkingLevel: 'low',
            thinkingHeadroom: 512,
          ),
          GeminiModelTarget(
            model: 'gemini-3.5-flash-lite',
            thinkingBudget: 512,
            thinkingHeadroom: 512,
          ),
        ],
    };
  }

  static final RegExp _proTokenRegex = RegExp(r'(?:^|[-_\s])pro(?:$|[-_\s])');

  /// Returns true for ChatGPT models heavier than the `gpt-6.2-sol` cap (e.g. `astra` / `pro`).
  static bool isAboveChatGptSolCap(String slug) {
    final l = slug.trim().toLowerCase();
    return l.contains('astra') || _proTokenRegex.hasMatch(l);
  }

  /// Returns true only for models that accept Responses API `reasoning.effort` without HTTP 400.
  static bool supportsChatGptReasoningEffort(String slug) {
    final l = slug.trim().toLowerCase();
    if (l.contains('mini') ||
        l.contains('nano') ||
        l.contains('luna') ||
        l.contains('instant') ||
        l.startsWith('gpt-4') ||
        l.startsWith('gpt-3.5')) {
      return false;
    }
    if (l.contains('sol')) return true;
    if (RegExp(r'^o[134](?:$|[-_])').hasMatch(l)) return true;
    return RegExp(r'^gpt-5(?:\.\d+)?(?:$|[-_])').hasMatch(l);
  }

  static int _chatGptSlugStrengthRank(String slug) {
    final l = slug.trim().toLowerCase();
    if (l.contains('nano')) return 10;
    if (l.startsWith('gpt-3.5')) return 15;
    if (l.contains('luna')) return 20;
    if (l.contains('instant')) return 25;
    if (l.contains('mini')) return 30;
    if (l.contains('fast')) return 35;
    if (l == 'gpt-6.2-sol' || l.startsWith('gpt-6.2-sol-')) return 60;
    if (l.contains('sol')) return 58;
    if (l.startsWith('gpt-4')) return 40;
    if (l.startsWith('gpt-5')) return 45;
    if (l.startsWith('gpt-6')) return 48;
    return 42;
  }

  /// Returns true for lightweight/Free-tier ChatGPT slugs that do not support reasoning effort.
  static bool isLightweightChatGptSlug(String slug) {
    return _chatGptSlugStrengthRank(slug) < 40 &&
        !supportsChatGptReasoningEffort(slug);
  }

  /// Detects whether a connected ChatGPT account exposes standard multi-tier models
  /// or only Free/basic lightweight models (or confirmed restricted/empty catalog).
  static ChatGptPlanCapability detectChatGptPlanCapability(
    List<String> visibleSlugs, {
    bool confirmedEmptyOrRestricted = false,
  }) {
    if (visibleSlugs.isEmpty) {
      return confirmedEmptyOrRestricted
          ? ChatGptPlanCapability.freeBasic
          : ChatGptPlanCapability.unknown;
    }
    final capped = visibleSlugs
        .where((s) => !isAboveChatGptSolCap(s))
        .toList(growable: false);
    final eligible = capped.isNotEmpty ? capped : visibleSlugs;
    for (final slug in eligible) {
      if (!isLightweightChatGptSlug(slug)) {
        return ChatGptPlanCapability.standard;
      }
    }
    return ChatGptPlanCapability.freeBasic;
  }

  /// Picks the next compatible step-down ChatGPT target when a higher tier fails
  /// with plan/model/quota errors, omitting `reasoning.effort` for maximum compatibility.
  static ChatGptModelTarget? selectChatGptStepDownTarget(
    List<String> visibleSlugs, {
    required Set<String> excludedSlugs,
  }) {
    final excludedLower =
        excludedSlugs.map((s) => s.trim().toLowerCase()).toSet();
    if (visibleSlugs.isEmpty) {
      if (!excludedLower.contains('gpt-6-luna')) {
        return const ChatGptModelTarget(modelSlug: 'gpt-6-luna');
      }
      return null;
    }

    final capped = visibleSlugs
        .where((s) => !isAboveChatGptSolCap(s))
        .toList(growable: false);
    final eligible = capped.isNotEmpty ? capped : visibleSlugs;
    final remaining = eligible
        .where((s) => !excludedLower.contains(s.trim().toLowerCase()))
        .toList(growable: false);
    if (remaining.isEmpty) return null;

    final indexed = <({int idx, int rank, String slug})>[
      for (var i = 0; i < remaining.length; i++)
        (idx: i, rank: _chatGptSlugStrengthRank(remaining[i]), slug: remaining[i]),
    ]..sort((a, b) {
        final cmp = a.rank.compareTo(b.rank);
        return cmp != 0 ? cmp : a.idx.compareTo(b.idx);
      });
    final lightweight = indexed
        .where((e) => isLightweightChatGptSlug(e.slug))
        .toList(growable: false);
    final picked = lightweight.isNotEmpty
        ? lightweight.last.slug
        : indexed.first.slug;
    return ChatGptModelTarget(modelSlug: picked);
  }

  /// Selects the ChatGPT target ordered from lightest (`Instant`) up to `gpt-6.2-sol`
  /// with `reasoning.effort: "medium"` for the UI's `High` tier.
  static ChatGptModelTarget selectChatGptTargetForTier(
    List<String> visibleSlugs,
    ChatModelTier tier, {
    String fallback = '',
  }) {
    if (visibleSlugs.isEmpty) {
      final cleanFallback = fallback.trim();
      if (cleanFallback.isNotEmpty && !isAboveChatGptSolCap(cleanFallback)) {
        final supportsReasoning = supportsChatGptReasoningEffort(cleanFallback);
        return ChatGptModelTarget(
          modelSlug: cleanFallback,
          reasoningEffort: supportsReasoning
              ? (tier == ChatModelTier.high ? 'medium' : 'low')
              : null,
        );
      }
      return const ChatGptModelTarget(modelSlug: 'gpt-6-luna');
    }

    final capped = visibleSlugs
        .where((s) => !isAboveChatGptSolCap(s))
        .toList(growable: false);
    final eligible = capped.isNotEmpty ? capped : visibleSlugs;

    final indexed = <({int idx, int rank, String slug})>[
      for (var i = 0; i < eligible.length; i++)
        (idx: i, rank: _chatGptSlugStrengthRank(eligible[i]), slug: eligible[i]),
    ]..sort((a, b) {
        final cmp = a.rank.compareTo(b.rank);
        return cmp != 0 ? cmp : a.idx.compareTo(b.idx);
      });
    final ordered = indexed.map((e) => e.slug).toList(growable: false);

    final exact62Sol = ordered.where(
      (s) => s.trim().toLowerCase() == 'gpt-6.2-sol',
    );
    final nonFastSol = ordered.where((s) {
      final l = s.toLowerCase();
      return l.contains('sol') && !l.contains('fast');
    });
    final topModel = exact62Sol.isNotEmpty
        ? exact62Sol.first
        : nonFastSol.isNotEmpty
            ? nonFastSol.last
            : ordered.last;
    final lowModel = ordered.first;

    switch (tier) {
      case ChatModelTier.high:
        return ChatGptModelTarget(
          modelSlug: topModel,
          reasoningEffort:
              supportsChatGptReasoningEffort(topModel) ? 'medium' : null,
        );
      case ChatModelTier.medium:
        final intermediates = ordered
            .where((s) => s != lowModel && s != topModel)
            .toList(growable: false);
        if (intermediates.isNotEmpty) {
          final mid = intermediates.last;
          return ChatGptModelTarget(
            modelSlug: mid,
            reasoningEffort:
                supportsChatGptReasoningEffort(mid) ? 'low' : null,
          );
        }
        return ChatGptModelTarget(
          modelSlug: topModel,
          reasoningEffort:
              supportsChatGptReasoningEffort(topModel) ? 'low' : null,
        );
      case ChatModelTier.instant:
        return ChatGptModelTarget(
          modelSlug: lowModel,
          reasoningEffort:
              supportsChatGptReasoningEffort(lowModel) ? 'low' : null,
        );
    }
  }

  /// Picks the appropriate ChatGPT plan model slug from `/v1/models` for the selected tier.
  static String selectChatGptSlugForTier(
    List<String> visibleSlugs,
    ChatModelTier tier, {
    String fallback = '',
  }) {
    return selectChatGptTargetForTier(
      visibleSlugs,
      tier,
      fallback: fallback,
    ).modelSlug;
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

  bool get isUsingAutoByokModel {
    final trimmed = byokModel.trim();
    return trimmed.isEmpty || trimmed == defaultModelFor(byokVendor);
  }

  String get effectiveByokModel {
    // If user left the field empty or on the vendor's standard default, let the active
    // chat tier (Instant / Medium / High) select the matching real model automatically.
    if (isUsingAutoByokModel) {
      return byokModelForTier(byokVendor, modelTier);
    }
    return byokModel.trim();
  }

  String get effectiveChatGptModel =>
      chatGptModel.trim().isNotEmpty ? chatGptModel.trim() : 'gpt-6-luna';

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
          ? (chatGptPlanTier == ChatGptPlanCapability.freeBasic
              ? 'ChatGPT (Ücretsiz Plan) bağlı · Yalnızca doğrulanmış Risale kaynaklarıyla'
              : 'ChatGPT hesabı bağlı · Yalnızca doğrulanmış Risale kaynaklarıyla')
          : 'ChatGPT bağlı değil · Şu an cihaz içi model aktif',
      AiProviderMode.byokApiKey => isByokConfigured
          ? '${vendorDisplayName(byokVendor)} bağlı · Yalnızca doğrulanmış Risale kaynaklarıyla'
          : 'API anahtarı girilmedi · Şu an cihaz içi model aktif',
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
    List<String>? chatGptEligibleModels,
    ChatGptPlanCapability? chatGptPlanTier,
    ChatModelTier? modelTier,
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
      chatGptEligibleModels:
          chatGptEligibleModels ?? this.chatGptEligibleModels,
      chatGptPlanTier: chatGptPlanTier ?? this.chatGptPlanTier,
      modelTier: modelTier ?? this.modelTier,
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
        'chatGptEligibleModels': chatGptEligibleModels,
        'chatGptPlanTier': chatGptPlanTier.name,
        'modelTier': modelTier.name,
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

    ChatModelTier parseTier(Object? raw) {
      for (final t in ChatModelTier.values) {
        if (t.name == raw) return t;
      }
      return ChatModelTier.medium;
    }

    ChatGptPlanCapability parsePlanTier(Object? raw) {
      for (final p in ChatGptPlanCapability.values) {
        if (p.name == raw) return p;
      }
      return ChatGptPlanCapability.unknown;
    }

    List<String> parseModels(Object? raw) {
      if (raw is! List<Object?>) return const <String>[];
      return raw
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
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
      chatGptEligibleModels: parseModels(json['chatGptEligibleModels']),
      chatGptPlanTier: parsePlanTier(json['chatGptPlanTier']),
      modelTier: parseTier(json['modelTier']),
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
          if ((settings.mode == AiProviderMode.chatGptOAuth &&
                  !settings.isChatGptConnected) ||
              (settings.mode == AiProviderMode.byokApiKey &&
                  !settings.isByokConfigured)) {
            settings = settings.copyWith(mode: AiProviderMode.localOnDevice);
          }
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

  Future<void> setModelTier(ChatModelTier tier) async {
    value = value.copyWith(modelTier: tier);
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
    List<String>? eligibleModels,
    ChatGptPlanCapability? planTier,
    bool switchToChatGpt = true,
  }) async {
    final cleanIssued = issuedClientId.trim();
    final nextIssued =
        (cleanIssued.isNotEmpty && cleanIssued != 'dynamic_agent_client')
            ? cleanIssued
            : value.issuedChatGptClientId;
    final cleanModels = eligibleModels
        ?.map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    value = value.copyWith(
      mode: switchToChatGpt ? AiProviderMode.chatGptOAuth : value.mode,
      issuedChatGptClientId: nextIssued,
      chatGptAccessToken: accessToken.trim(),
      chatGptRefreshToken: refreshToken.trim().isNotEmpty
          ? refreshToken.trim()
          : (switchToChatGpt ? '' : value.chatGptRefreshToken),
      chatGptTokenExpiryUtc: expiresAtUtc,
      clearChatGptExpiry: switchToChatGpt && expiresAtUtc == null,
      chatGptAccountLabel: accountLabel.trim().isNotEmpty
          ? accountLabel.trim()
          : (switchToChatGpt ? '' : value.chatGptAccountLabel),
      chatGptModel: switchToChatGpt
          ? (model ?? '').trim()
          : (model ?? value.chatGptModel),
      chatGptEligibleModels: switchToChatGpt
          ? (cleanModels ?? const <String>[])
          : (cleanModels ?? value.chatGptEligibleModels),
      chatGptPlanTier: switchToChatGpt
          ? (planTier ?? ChatGptPlanCapability.unknown)
          : (planTier ?? value.chatGptPlanTier),
    );
    await _persist();
  }

  Future<void> updateChatGptCatalog({
    required List<String> eligibleModels,
    required ChatGptPlanCapability planTier,
    String? defaultModel,
  }) async {
    final cleanModels = eligibleModels
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final nextModel = defaultModel != null &&
            (defaultModel.trim().isNotEmpty || value.chatGptModel.trim().isEmpty)
        ? defaultModel.trim()
        : value.chatGptModel;
    value = value.copyWith(
      chatGptEligibleModels: cleanModels,
      chatGptPlanTier: planTier,
      chatGptModel: nextModel,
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
      chatGptModel: '',
      chatGptEligibleModels: const <String>[],
      chatGptPlanTier: ChatGptPlanCapability.unknown,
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
      await tmp.rename(file.path);
      if (Platform.isLinux || Platform.isMacOS) {
        try {
          await Process.run('chmod', <String>['600', file.path]);
        } catch (_) {
          // Sandboxed desktop builds may disallow spawning chmod; prefs are already saved.
        }
      }
    } catch (_) {
      // Best-effort local persistence.
    }
  }
}
