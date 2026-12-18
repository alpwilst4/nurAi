/// Hardware RAM & thermal capability profile governing graceful LSP degradation.
enum DeviceCapabilityTier {
  /// 3 GB RAM or thermal/low-battery circuit breaker active: strictly library + verified cards.
  tier3GbLibraryOnly(supportsLocalLlm: false, maxContextTokens: 0),

  /// 4 GB RAM: library + optional compact semantic index; generative LLM disabled by default.
  tier4GbSemanticOptional(supportsLocalLlm: false, maxContextTokens: 512),

  /// 6 GB RAM (after device benchmark passes): compact 2B/E2B single-model mode.
  tier6GbCompactLlm(supportsLocalLlm: true, maxContextTokens: 1024),

  /// 8 GB RAM: standard 2B/E2B local closed-world bridge mode.
  tier8GbStandardLlm(supportsLocalLlm: true, maxContextTokens: 2048),

  /// 12 GB+ RAM: 2B or benchmark-proven 4B local mode.
  tier12GbExtendedLlm(supportsLocalLlm: true, maxContextTokens: 4096);

  const DeviceCapabilityTier({
    required this.supportsLocalLlm,
    required this.maxContextTokens,
  });

  final bool supportsLocalLlm;
  final int maxContextTokens;
}

/// Runtime device telemetry snapshot used only locally to decide safe AI execution.
final class DeviceRuntimeStatus {
  const DeviceRuntimeStatus({
    required this.tier,
    required this.isLocalModelInstalled,
    this.isLowPowerMode = false,
    this.isThermalThrottled = false,
    this.recentOomCrashCount = 0,
  });

  final DeviceCapabilityTier tier;
  final bool isLocalModelInstalled;
  final bool isLowPowerMode;
  final bool isThermalThrottled;
  final int recentOomCrashCount;

  /// Circuit breaker: automatically falls back to deterministic card/quote mode on stress.
  bool get canRunLocalLlm =>
      tier.supportsLocalLlm &&
      isLocalModelInstalled &&
      !isLowPowerMode &&
      !isThermalThrottled &&
      recentOomCrashCount < 2;
}
