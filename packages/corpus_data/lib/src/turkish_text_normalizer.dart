/// Normalizes Turkish, Ottoman-Latin variants, and Arabic diacritics/tatweel
/// strictly on a separate search copy — never mutating original canonical text.
final class TurkishTextNormalizer {
  const TurkishTextNormalizer();

  static final RegExp _arabicDiacriticsAndTatweel = RegExp(
    r'[\u0640\u064B-\u065F\u0670]',
  );
  static final RegExp _apostrophes = RegExp(r"[’‘'`´]");
  static final RegExp _nonAlnum = RegExp(r'[^a-z0-9\u0600-\u06FF\s]');
  static final RegExp _multiSpace = RegExp(r'\s+');

  String normalize(String raw) {
    return raw
        .replaceAll(_arabicDiacriticsAndTatweel, '')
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

  static const Set<String> turkishStopwords = <String>{
    've', 'veya', 'ile', 'icin', 'ama', 'fakat', 'lakin', 'cunku', 'gibi', 'kadar',
    'daha', 'cok', 'az', 'bu', 'su', 'bir', 'de', 'da', 'ki', 'mi', 'mu', 'ne',
    'nedir', 'nasil', 'neden', 'nicin', 'ben', 'sen', 'biz', 'siz', 'bana', 'beni',
    'benim', 'sana', 'seni', 'kendi', 'kendimi', 'kendini', 'her', 'hic', 'tum',
    'butun', 'olarak', 'olan', 'olur', 'degil', 'var', 'yok', 'yuzunden',
    'karsisinda', 'icinde', 'uzerinde', 'hakkinda', 'baglaminda', 'konusunda',
    'pasaj', 'pasajda', 'metin', 'metinde', 'metinlerinde', 'risale', 'risalei',
    'nur', 'gore', 'son', 'uzun', 'suredir', 'devam', 'eden', 'artik', 'hissediyorum',
    'istiyorum', 'misin', 'musun', 'midir', 'mudur', 'sozu', 'ifade', 'eder',
    'anlatilir', 'aciklaniyor', 'izah', 'edilir', 'birlikte', 'onerir', 'karsilastirir',
    'kimse', 'yildir', 'etti', 'geceleri', 'icim', 'icimdeki',
  };

  static const Set<String> conversationalFillerTokens = <String>{
    'anlat', 'anlatiyor', 'anlatir', 'soyle', 'soyluyor', 'soyler',
    'diyor', 'dedi', 'kitabinda', 'kitabi', 'eserinde', 'eseri',
    'risalesinde', 'risalesi', 'bolumunde', 'konuda', 'said', 'nursi',
    'bediuzzaman', 'ustad', 'hazretleri', 'efendi', 'bilgi', 'ver',
    'acikla', 'ozetle', 'geciyor',
  };

  static final RegExp _arabicScriptRegex = RegExp(r'[\u0600-\u06FF]');

  static const List<(String, String)> _irregularStemPrefixes = <(String, String)>[
    ('sabr', 'sabir'),
    ('sukr', 'sukur'),
    ('zikr', 'zikir'),
    ('fikr', 'fikir'),
    ('omr', 'omur'),
    ('kabr', 'kabir'),
    ('nefs', 'nefis'),
    ('rizk', 'rizik'),
    ('vakt', 'vakit'),
    ('akl', 'akil'),
    ('kalb', 'kalp'),
    ('hukm', 'hukum'),
    ('zulm', 'zulum'),
    ('ilm', 'ilim'),
    ('hastalig', 'hastalik'),
    ('kirginlig', 'kirginlik'),
    ('haksizlig', 'haksizlik'),
    ('yalnizlig', 'yalnizlik'),
    ('umutsuzlug', 'umutsuzluk'),
  ];

  static const List<String> _turkishSuffixes = <String>[
    'larindan', 'lerinden', 'larini', 'lerini', 'larina', 'lerine',
    'lardan', 'lerden', 'larda', 'lerde', 'larim', 'lerim', 'lari', 'leri',
    'indan', 'inden', 'undan', 'unden', 'imiz', 'umuz', 'iniz', 'unuz',
    'lar', 'ler', 'dan', 'den', 'tan', 'ten', 'yim', 'yum', 'im', 'um',
    'in', 'un', 'da', 'de', 'ta', 'te', 'ya', 'ye', 'yi', 'yu',
    'i', 'u', 'a', 'e',
  ];

  static List<String> expandTurkishStems(String token) {
    if (_arabicScriptRegex.hasMatch(token)) {
      return <String>[token];
    }
    final variants = <String>[token];
    for (final (prefix, root) in _irregularStemPrefixes) {
      if (token.startsWith(prefix) && !variants.contains(root)) {
        variants.add(root);
      }
    }
    for (final suf in _turkishSuffixes) {
      if (token.endsWith(suf) && token.length - suf.length >= 4) {
        final stem = token.substring(0, token.length - suf.length);
        if (!variants.contains(stem)) variants.add(stem);
        if (stem.endsWith('g') && stem.length >= 4) {
          final hardened = '${stem.substring(0, stem.length - 1)}k';
          if (!variants.contains(hardened)) variants.add(hardened);
        }
        break;
      }
    }
    return variants;
  }

  Set<String> tokenize(String raw) {
    final norm = normalize(raw);
    if (norm.isEmpty) return const <String>{};
    return norm
        .split(' ')
        .where((token) => token.length >= 2)
        .toSet();
  }

  /// Stopword-filtered, stem-expanded search tokens for Turkish retrieval & theme matching.
  Set<String> tokenizeWithStems(String raw) {
    final rawTokens = tokenize(raw);
    if (rawTokens.isEmpty) return const <String>{};
    final filtered = rawTokens
        .where((t) => !turkishStopwords.contains(t))
        .toList(growable: false);
    final chosen = filtered.isNotEmpty ? filtered : rawTokens;
    final expanded = <String>{};
    for (final tok in chosen) {
      expanded.addAll(expandTurkishStems(tok));
    }
    return expanded;
  }

  /// High-precision core tokens for FTS5 AND retrieval: strips conversational filler
  /// words (e.g. "said", "nursi", "kitabinda", "anlatiyor") only when at least one
  /// substantive term remains.
  Set<String> tokenizeCoreTerms(String raw) {
    final stemmed = tokenizeWithStems(raw);
    if (stemmed.isEmpty) return const <String>{};
    final core = stemmed
        .where((t) => !conversationalFillerTokens.contains(t))
        .toSet();
    return core.isNotEmpty ? core : stemmed;
  }

  /// Word-boundary + Turkish-stem keyword matcher preventing mid-word false positives
  /// (e.g. "kin" inside "sikintisi" or "ene" inside "seneca", or "birlik" inside stopword "birlikte").
  bool matchesNormalizedKeyword({
    required String normalizedText,
    required Set<String> stemmedTokens,
    required String normalizedKeyword,
  }) {
    final kw = normalizedKeyword.trim();
    if (kw.isEmpty) return false;
    if (kw.contains(' ')) {
      final pattern = RegExp('(?:^|\\s)${RegExp.escape(kw)}(?:\\s|\$)');
      if (pattern.hasMatch(normalizedText)) return true;
      final prefixPattern = RegExp('(?:^|\\s)${RegExp.escape(kw)}');
      return prefixPattern.hasMatch(normalizedText);
    }
    if (stemmedTokens.contains(kw)) return true;
    if (kw.length <= 3) return false;
    for (final tok in stemmedTokens) {
      if (tok.startsWith(kw)) return true;
    }
    return false;
  }
}
