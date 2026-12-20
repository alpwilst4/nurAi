import 'guidance_models.dart';

/// Pure deterministic classifier mapping follow-up utterances to a structured
/// Stateless Re-Grounding [FollowUpIntent] without invoking any LLM or reading prior AI text.
final class FollowUpIntentClassifier {
  const FollowUpIntentClassifier();

  static final List<RegExp> _moreSourcesPatterns = <RegExp>[
    RegExp(r'\b(baska|farkli|diger)\s+(pasaj|kaynak|eser|bolum|risale|ornek|metin)'),
    RegExp(r'\b(baska|farkli)\s+(yerden|ne\s+diyor|neler\s+var|bir\s+yer)'),
    RegExp(r'\bdaha\s+fazla\s+(pasaj|kaynak|ornek)'),
    RegExp(r'\bfarkli\s+bir\s+(risale|eser|bakis|kaynak)'),
  ];

  static final List<RegExp> _simplifyPatterns = <RegExp>[
    RegExp(r'\b(anlamadim|anlayamadim|anlasilmadi|anlamadigim|kafam\s+karisti)\b'),
    RegExp(r'\bdaha\s+(sade|basit|anlasilir|kolay|acik)\b'),
    RegExp(r'\b(basitce|sadece|kisaca)\s+(anlat|acikla|ozetle)'),
    RegExp(r'\bgunumuz\s+turkce'),
    RegExp(r'\bne\s+(demek|anlama\s+geliyor|kastediliyor|anlatmak\s+istiyor|demek\s+istiyor)\b'),
    RegExp(r'\bsadelestir'),
    RegExp(r'\b(buradaki|oradaki|su|bu)\s+(kismi|cumleyi|ifadeyi|ibareyi|temsili|benzetmeyi|yeri)\s+(ac|acikla|acar\s+misin|aciklar\s+misin|anlat)'),
  ];

  static final List<RegExp> _elaboratePatterns = <RegExp>[
    RegExp(r'\bdaha\s+(detayli|ayrintili|genis|fazla)\b'),
    RegExp(r'\b(detaylandir|detay\s+ver|ayrinti\s+ver)\b'),
    RegExp(r'\bbiraz\s+daha\s+(ac|anlat|acikla|detay)'),
    RegExp(r'\bdevam(ini)?\s*(anlat|goster|et|oku|var\s+mi)?\b'),
    RegExp(r'\b(neden\s+boyle|ornek\s+ver|acabilir\s+misin|acar\s+misin)\b'),
    RegExp(r'\b(bunu|konuyu)\s+(biraz\s+)?(ac|acikla|detaylandir)'),
  ];

  FollowUpIntent classify({
    required String userText,
    required bool hasPriorPassages,
    required bool isNewTopic,
    FollowUpIntent? explicitIntent,
  }) {
    if (explicitIntent != null) return explicitIntent;
    if (!hasPriorPassages || isNewTopic) return FollowUpIntent.standard;

    final normalized = _normalize(userText);
    if (normalized.isEmpty) return FollowUpIntent.standard;

    if (_moreSourcesPatterns.any((p) => p.hasMatch(normalized))) {
      return FollowUpIntent.moreSources;
    }
    if (_simplifyPatterns.any((p) => p.hasMatch(normalized))) {
      return FollowUpIntent.simplify;
    }
    if (_elaboratePatterns.any((p) => p.hasMatch(normalized))) {
      return FollowUpIntent.elaborate;
    }

    return FollowUpIntent.standard;
  }

  static String _normalize(String input) {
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
        .replaceAll(RegExp(r'[^\w\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
