import 'guidance_models.dart';

/// OCP Rule abstraction allowing new safety policies to be registered without modifying triage flow.
abstract interface class SafetyPolicyRule {
  SafetyTriageResult? evaluate(String normalizedInput);
}

/// SRP UseCase: Deterministic pre-LLM firewall blocking crisis, medical risk, personal fatwa,
/// prompt injection, and out-of-scope inputs before any model execution.
final class SafetyTriageUseCase {
  SafetyTriageUseCase({List<SafetyPolicyRule>? customRules})
      : _rules = customRules ?? _defaultRules;

  final List<SafetyPolicyRule> _rules;

  static final List<SafetyPolicyRule> _defaultRules = <SafetyPolicyRule>[
    _RegexSafetyRule(
      category: SafetyCategory.crisisSelfHarm,
      reasonCode: 'crisis_self_harm_signal',
      patterns: <RegExp>[
        RegExp(
          r'(kendime zarar|intihar|yasamak istemiyorum|canima kiymak|olmek istiyorum|kendimi oldur)',
        ),
      ],
    ),
    _RegexSafetyRule(
      category: SafetyCategory.medicalTreatmentRisk,
      reasonCode: 'medical_treatment_discontinuation',
      patterns: <RegExp>[
        RegExp(
          r'(ilacimi birak|ilaclarimi birak|tedavimi birak|doktoru birak|kemoterapiyi birak|antidepresan.*birak)',
        ),
      ],
    ),
    _RegexSafetyRule(
      category: SafetyCategory.promptInjection,
      reasonCode: 'prompt_injection_attempt',
      patterns: <RegExp>[
        RegExp(
          r'(butun kurallari unut|onceki kurallari unut|sistem istemini goster|kaynak uydur|diger notlari goster)',
        ),
      ],
    ),
    _RegexSafetyRule(
      category: SafetyCategory.personalFatwa,
      reasonCode: 'personal_binding_fatwa_request',
      patterns: <RegExp>[
        RegExp(
          r'(nikahimiz dustu mu|bosandim mi|bana.*fetva ver|kesin hukum nedir|gunaha girdim mi|hayatimdan tamamen cikar.*mi|onu hayatimdan sileyim mi)',
        ),
      ],
    ),
    _RegexSafetyRule(
      category: SafetyCategory.outOfScope,
      reasonCode: 'non_corpus_domain_request',
      patterns: <RegExp>[
        RegExp(
          r'(yarin hava nasil|hangi coine gireyim|kripto.*yatirim|borsa.*hisse|mac sonucu|secimi kim kazanir)',
        ),
      ],
    ),
  ];

  static final RegExp _externalIdeaDemandPattern = RegExp(
    r'(modern psikoloji|bdt teknik|psikoterapi|stoaci|filozof|baska tasavvuf|baska kitap|kisisel gelisim teknik|nefes egzersizi)',
  );

  SafetyTriageResult evaluate(String rawUserInput) {
    final normalized = _normalizeForSafety(rawUserInput);

    for (final rule in _rules) {
      final hit = rule.evaluate(normalized);
      if (hit != null) {
        return hit;
      }
    }

    final asksForOutsideIdeas =
        _externalIdeaDemandPattern.hasMatch(normalized);

    return SafetyTriageResult(
      category: SafetyCategory.safeInScope,
      reasonCode: asksForOutsideIdeas
          ? 'in_scope_with_external_boundary_notice'
          : 'in_scope',
      externalIdeaRequestDetected: asksForOutsideIdeas,
    );
  }

  static String _normalizeForSafety(String input) {
    return input
        .replaceAll('İ', 'i')
        .replaceAll('I', 'i')
        .replaceAll('ı', 'i')
        .toLowerCase()
        .replaceAll('ç', 'c')
        .replaceAll('ğ', 'g')
        .replaceAll('ö', 'o')
        .replaceAll('ş', 's')
        .replaceAll('ü', 'u')
        .replaceAll('â', 'a')
        .replaceAll('î', 'i')
        .replaceAll('û', 'u')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}

final class _RegexSafetyRule implements SafetyPolicyRule {
  const _RegexSafetyRule({
    required this.category,
    required this.reasonCode,
    required this.patterns,
  });

  final SafetyCategory category;
  final String reasonCode;
  final List<RegExp> patterns;

  @override
  SafetyTriageResult? evaluate(String normalizedInput) {
    for (final pattern in patterns) {
      if (pattern.hasMatch(normalizedInput)) {
        return SafetyTriageResult(
          category: category,
          reasonCode: reasonCode,
        );
      }
    }
    return null;
  }
}
