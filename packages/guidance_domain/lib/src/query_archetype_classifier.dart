import 'guidance_models.dart';
import 'work_and_language_target_detector.dart';

/// Structured result of pure-Dart deterministic query archetype analysis.
final class QueryArchetypeAnalysis {
  const QueryArchetypeAnalysis({
    required this.archetype,
    this.requestedPassageCount,
    this.isMixedSelection = false,
    this.usesDeicticBookScope = false,
    this.usesDeicticChapterScope = false,
    this.referencedPassageIndex,
    this.clarificationTargetTerm,
  });

  final QueryResponseArchetype archetype;

  /// Non-null (`1..7`, default `3`) when [archetype] is [QueryResponseArchetype.curatedSelection].
  final int? requestedPassageCount;

  /// True when the user asked for a mixed/random selection across different works
  /// ("karışık 3 tane ver", "rastgele 4 pasaj", "farklı kitaplardan").
  final bool isMixedSelection;

  /// True when the user points to the active conversation's book ("bu kitapta", "burada", "bu eserde").
  final bool usesDeicticBookScope;

  /// True when the user points specifically to the active chapter ("bu bölümde", "bu mektupta", "bu sözde").
  final bool usesDeicticChapterScope;

  /// Optional 0-based index into the last turn's displayed passages ("1. pasaj" -> 0, "2. pasajı anlamadım" -> 1, "son pasaj" -> -1).
  final int? referencedPassageIndex;

  /// Optional quoted phrase or term before "ne demek / anlamı ne" for targeted lexicon hydration.
  final String? clarificationTargetTerm;
}

/// Pure-Dart deterministic classifier separating user turns into 5 distinct
/// [QueryResponseArchetype]s so retrieval, prompt structure, and opening style
/// match the exact nature of the user's request.
final class QueryArchetypeClassifier {
  const QueryArchetypeClassifier();

  static const int defaultSelectionCount = 3;
  static const int maxSelectionCount = 7;

  static final RegExp _apostrophes = RegExp(r"[’‘'`´]");
  static final RegExp _nonAlnum = RegExp(r'[^a-z0-9\s]');
  static final RegExp _multiSpace = RegExp(r'\s+');

  // --- Deictic scope markers ("bu kitapta", "burada", "bu bölümden") ---
  static final RegExp _deicticChapterRegex = RegExp(
    r'\b(bu\s+(bolum|mektup|mektub|soz|lema|sua|bab|kisim)(?:da|de|ta|te|dan|den|tan|ten|un|in|a|e)?)\b',
  );

  static final RegExp _deicticBookRegex = RegExp(
    r'\b(bu\s+(kitap|kitab|eser|risale)(?:ta|te|da|de|tan|ten|dan|den|in|un|a|e)?|ayni\s+(kitap|kitab|eser)(?:ta|tan|da|dan)?|burada|buradan|buradaki)\b',
  );

  // --- Curated / Mixed / Count-based selection cues ---
  static final RegExp _mixedSelectionCueRegex = RegExp(
    r'\b(karisik|rastgele|tesadufi|farkli\s+(?:kitap|eser|risale)(?:lar)?(?:dan|den)?|cesitli\s+(?:kitap|eser|risale)(?:lar)?(?:dan|den)?)\b',
  );

  static final RegExp _curatedSuperlativeCueRegex = RegExp(
    r'\b(en\s+(?:guzel|etkileyici|carpici|onemli|sevilen|meshur|derin)|secme|secki|favori)\b',
  );

  static final RegExp _selectionActionOrNounRegex = RegExp(
    r'\b(ver|versene|verir\s+misin|sec|secsene|oner|onersene|goster|getir|cikar|paylas|listele|tane|adet|pasaj|bolum|alinti|kisim|yer|soz|mektup|ornek)\b',
  );

  static final RegExp _explicitPluralCountSelectionRegex = RegExp(
    r'\b(\d{1,2}|iki|uc|dort|bes|alti|yedi|birkac)\s+(?:tane|adet|farkli|ayri|guzel|kisa|etkileyici)?\s*(?:tane|adet|pasaj|bolum|alinti|yer|kisim|ornek)?\s*(?:daha\s+)?(?:ver|versene|verir\s+misin|sec|oner|goster|getir|cikar|paylas)\b',
  );

  static final RegExp _moreCountContinuationRegex = RegExp(
    r'\b(\d{1,2}|iki|uc|dort|bes|alti|yedi)\s+tane\s+daha\b',
  );

  static const Map<String, int> _cardinalWordToInt = <String, int>{
    'bir': 1,
    'iki': 2,
    'uc': 3,
    'dort': 4,
    'bes': 5,
    'alti': 6,
    'yedi': 7,
    'sekiz': 8,
    'dokuz': 9,
    'on': 10,
    'birkac': 3,
  };

  // --- Passage / Term / Unclear-Part Clarification cues ---
  static final List<RegExp> _clarificationPatterns = <RegExp>[
    RegExp(r'\b(anlamadim|anlayamadim|anlasilmadi|anlamakta\s+zorlandim|tam\s+oturmadi|kafam\s+karisti)\b'),
    RegExp(r'\banlamadigim\b'),
    RegExp(r'\bdaha\s+(sade|basit|anlasilir|kolay|acik)\b'),
    RegExp(r'\b(basitce|sadelestir|gunumuz\s+turkce)'),
    RegExp(r'\bne\s+(demek|anlama\s+geliyor|kastediliyor|anlatmak\s+istiyor|demek\s+istiyor)\b'),
    RegExp(r'\b(buradaki|oradaki|su|bu)\s+(kismi|cumleyi|ifadeyi|ibareyi|sozu|temsili|benzetmeyi|paragrafi|yeri)\s+(ac|acikla|acar\s+misin|aciklar\s+misin|anlat|izah\s+et)'),
    RegExp(r'\b(temsil|temsili|benzetme|benzetmeyi)\s+(biraz\s+)?(ac|acikla|acar\s+misin|anlamadim)'),
    RegExp(r'\b(\d{1,2}|birinci|ikinci|ucuncu|dorduncu|besinci|altinci|yedinci|ilk|son)\s*(?:pasaj|alinti|bolum|kisim|paragraf)?(?:i|u|da|de|daki|deki|sini|sunu)?\s+(?:anlamadim|ac|acikla|acar\s+misin|sadelestir|ne\s+anlatiyor|ne\s+demek)'),
  ];

  static final RegExp _rawPassageIndexRegex = RegExp(
    r"(?:^|\s)(?:(\d{1,2})\s*(?:\.|['’‘`´]?\s*(?:inci|ıncı|uncu|üncü|nci|ncı|ncu|ncü|si|sı|su|sü))?|"
    r'(birinci|ikinci|üçüncü|ucuncu|dördüncü|dorduncu|beşinci|besinci|altıncı|altinci|yedinci|ilk|son|sonuncu))\s*'
    r'(?:pasaj|alıntı|alinti|paragraf|madde|örnek|ornek|bölüm|bolum|kısım|kisim|yer|si|sı|su|sü)?\b',
    caseSensitive: false,
  );

  static final RegExp _quotedTermRegex = RegExp(
    r'''["“”'‘’]([^"“”'‘’]{2,80})["“”'‘’]''',
  );

  static final RegExp _termBeforeMeaningRegex = RegExp(
    r'\b(?:buradaki\s+|oradaki\s+|pasajdaki\s+|metindeki\s+)?([a-z0-9]{3,}(?:\s+[a-z0-9]{3,}){0,2})\s+(?:ne\s+demek|ne\s+anlama\s+geliyor|nedir\s+burada|ifadesi\s+ne\s+demek)\b',
  );

  static const Set<String> _nonTermPronouns = <String>{
    'bu', 'su', 'o', 'bunu', 'sunu', 'burada', 'orada', 'burasi', 'orasi',
    'peki', 'yani', 'tam', 'olarak', 'buradaki', 'oradaki', 'pasajda', 'cumle',
  };

  // --- First-person emotional distress / life-struggle markers ---
  static final RegExp _personalDistressRegex = RegExp(
    r'\b(yoruldum|cok\s+yorgunum|bunaldim|daraldim|icim\s+daraliyor|sikildim|'
    r'korkuyorum|endiseliyim|kaygiliyim|kaygi\s+duyuyorum|uzgunum|uzuluyorum|'
    r'kirginim|kirildim|kuskunum|ofkeliyim|sabrim\s+(?:kalmadi|tukendi|bitti)|'
    r'dayanamiyorum|tukettim|tukendim|caresizim|caresiz\s+hissediyorum|'
    r'umudumu\s+kaybettim|umutsuzum|yalnizim|yalnizlik\s+cekiyorum|'
    r'isimi\s+kaybettim|issiz\s+kaldim|borcum\s+var|gecinemiyorum|'
    r'hastayim|hastaligim|agrim\s+var|moralim\s+bozuk|kendimi\s+kotu|'
    r'vesvese\s+(?:geliyor|var|yasiyorum)|kafamdan\s+atamiyorum|'
    r'agliyorum|uyuyamiyorum|basarisiz\s+oldum|kazanamadim|kaybettim|vefat\s+etti)\b',
  );

  QueryArchetypeAnalysis analyze({
    required String userText,
    required RetrievalTarget target,
    required FollowUpIntent followUpIntent,
    required List<String> freshThemeCodes,
    required List<String> anchorThemeCodes,
    required bool hasPriorPassages,
    required bool isNewTopic,
  }) {
    final trimmed = userText.trim();
    final normalized = _normalize(trimmed);
    if (normalized.isEmpty) {
      return const QueryArchetypeAnalysis(
        archetype: QueryResponseArchetype.conceptInquiry,
      );
    }

    final usesDeicticChapter = _deicticChapterRegex.hasMatch(normalized);
    final usesDeicticBook =
        usesDeicticChapter || _deicticBookRegex.hasMatch(normalized);

    // 1. Explicit simplify intent or unclear-part / term clarification query
    final isClarification = followUpIntent == FollowUpIntent.simplify ||
        _isClarificationQuery(trimmed, normalized, hasPriorPassages);
    if (isClarification) {
      return QueryArchetypeAnalysis(
        archetype: QueryResponseArchetype.passageClarification,
        usesDeicticBookScope: usesDeicticBook,
        usesDeicticChapterScope: usesDeicticChapter,
        referencedPassageIndex:
            hasPriorPassages ? _extractReferencedPassageIndex(trimmed) : null,
        clarificationTargetTerm: _extractClarificationTargetTerm(
          trimmed,
          normalized,
        ),
      );
    }

    // 2. Curated / Mixed / Count-based passage selection ("bu kitapta en güzel 3 tane", "karışık 3 tane ver")
    final curationMatch = _detectCuratedSelection(
      rawText: trimmed,
      normalized: normalized,
      target: target,
    );
    if (curationMatch != null) {
      return QueryArchetypeAnalysis(
        archetype: QueryResponseArchetype.curatedSelection,
        requestedPassageCount: curationMatch.count,
        isMixedSelection: curationMatch.isMixed,
        usesDeicticBookScope: usesDeicticBook,
        usesDeicticChapterScope: usesDeicticChapter,
      );
    }

    final hasPersonalDistress = _personalDistressRegex.hasMatch(normalized);

    // 3. Numbered treatise / chapter or specific work study ("2. Mektup'tan anlat", "Ta'lîkât ne anlatıyor?")
    if (!hasPersonalDistress &&
        (target.chapterFilters.isNotEmpty || target.workIds.isNotEmpty)) {
      return QueryArchetypeAnalysis(
        archetype: QueryResponseArchetype.chapterOrWorkStudy,
        usesDeicticBookScope: usesDeicticBook,
        usesDeicticChapterScope: usesDeicticChapter,
      );
    }

    // 4. Emotional companion vs Direct conceptual inquiry
    final continuingEmotionalTurn = !isNewTopic &&
        anchorThemeCodes.isNotEmpty &&
        followUpIntent != FollowUpIntent.standard;
    if (hasPersonalDistress || continuingEmotionalTurn) {
      return QueryArchetypeAnalysis(
        archetype: QueryResponseArchetype.emotionalCompanion,
        usesDeicticBookScope: usesDeicticBook,
        usesDeicticChapterScope: usesDeicticChapter,
      );
    }

    return QueryArchetypeAnalysis(
      archetype: QueryResponseArchetype.conceptInquiry,
      usesDeicticBookScope: usesDeicticBook,
      usesDeicticChapterScope: usesDeicticChapter,
    );
  }

  ({int count, bool isMixed})? _detectCuratedSelection({
    required String rawText,
    required String normalized,
    required RetrievalTarget target,
  }) {
    final hasMixedCue = _mixedSelectionCueRegex.hasMatch(normalized);
    final hasSuperlativeCue =
        _curatedSuperlativeCueRegex.hasMatch(normalized);
    final hasActionOrNoun = _selectionActionOrNounRegex.hasMatch(normalized);
    final pluralMatch = _explicitPluralCountSelectionRegex.firstMatch(normalized);
    final moreCountMatch = _moreCountContinuationRegex.firstMatch(normalized);

    final isCuration = (hasMixedCue && hasActionOrNoun) ||
        (hasSuperlativeCue && hasActionOrNoun) ||
        pluralMatch != null ||
        moreCountMatch != null;
    if (!isCuration) return null;

    final extractedCount = _extractSelectionCount(
      rawText: rawText,
      normalized: normalized,
      hasChapterOrdinals: target.chapterFilters.isNotEmpty,
    );
    final isMixed = hasMixedCue && target.workIds.isEmpty;
    return (count: extractedCount, isMixed: isMixed);
  }

  int _extractSelectionCount({
    required String rawText,
    required String normalized,
    required bool hasChapterOrdinals,
  }) {
    // Strip explicit ordinal numbers ("3. Söz'den en güzel 2 tane ver" -> strip "3.")
    // so the chapter number is never mistaken for the requested item count.
    var strippedRaw = rawText;
    if (hasChapterOrdinals) {
      strippedRaw = strippedRaw.replaceAll(
        RegExp(
          r"\b\d{1,3}\s*(?:\.|['’‘`´]?\s*(?:inci|ıncı|uncu|üncü|nci|ncı|ncu|ncü))",
          caseSensitive: false,
        ),
        ' ',
      );
    }
    final strippedNorm = _normalize(strippedRaw);
    final tokens = strippedNorm.split(' ').where((t) => t.isNotEmpty).toList();

    for (final tok in tokens) {
      final digitVal = int.tryParse(tok);
      if (digitVal != null && digitVal >= 1 && digitVal <= 50) {
        return digitVal.clamp(1, maxSelectionCount);
      }
      final wordVal = _cardinalWordToInt[tok];
      // Ignore bare 'bir' ("bir kitapta en güzel pasajlar") unless explicitly "1 tane"
      if (wordVal != null && wordVal >= 2) {
        return wordVal.clamp(1, maxSelectionCount);
      }
    }
    if (RegExp(r'\b(1|bir)\s+(tane|adet)\b').hasMatch(strippedNorm)) {
      return 1;
    }
    return defaultSelectionCount;
  }

  bool _isClarificationQuery(
    String rawText,
    String normalized,
    bool hasPriorPassages,
  ) {
    if (_clarificationPatterns.any((p) => p.hasMatch(normalized))) {
      return true;
    }
    // Quoted term + "nedir / açıkla" when discussing a passage
    if (hasPriorPassages &&
        _quotedTermRegex.hasMatch(rawText) &&
        RegExp(r'\b(nedir|acikla|anlami|mana|manasi|kastediliyor)\b')
            .hasMatch(normalized)) {
      return true;
    }
    return false;
  }

  int? _extractReferencedPassageIndex(String rawText) {
    final match = _rawPassageIndexRegex.firstMatch(rawText);
    if (match == null) return null;
    final digitStr = match.group(1);
    if (digitStr != null) {
      final n = int.tryParse(digitStr);
      if (n != null && n >= 1 && n <= 10) {
        return n - 1;
      }
    }
    final wordRaw = match.group(2);
    if (wordRaw != null) {
      final w = _normalize(wordRaw);
      return switch (w) {
        'birinci' || 'ilk' => 0,
        'ikinci' => 1,
        'ucuncu' => 2,
        'dorduncu' => 3,
        'besinci' => 4,
        'altinci' => 5,
        'yedinci' => 6,
        'son' || 'sonuncu' => -1,
        _ => null,
      };
    }
    return null;
  }

  String? _extractClarificationTargetTerm(String rawText, String normalized) {
    final quoted = _quotedTermRegex.firstMatch(rawText);
    if (quoted != null) {
      final val = quoted.group(1)?.trim();
      if (val != null && val.length >= 2) return val;
    }
    final beforeMeaning = _termBeforeMeaningRegex.firstMatch(normalized);
    if (beforeMeaning != null) {
      final rawCandidate = beforeMeaning.group(1)!.trim();
      final filteredWords = rawCandidate
          .split(' ')
          .where((w) => w.isNotEmpty && !_nonTermPronouns.contains(w))
          .toList(growable: false);
      if (filteredWords.isNotEmpty) {
        return filteredWords.join(' ');
      }
    }
    return null;
  }

  static String _normalize(String raw) {
    return raw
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
        .replaceAll(_apostrophes, '')
        .replaceAll(_nonAlnum, ' ')
        .replaceAll(_multiSpace, ' ')
        .trim();
  }
}
