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
    'ye', 'ya', 'yi', 'yu', 'nin', 'nun', 'in', 'un', 'en',
  };

  static const Set<String> conversationalFillerTokens = <String>{
    'anlat', 'anlatiyor', 'anlatir', 'soyle', 'soyluyor', 'soyler',
    'diyor', 'dedi', 'kitabinda', 'kitabi', 'eserinde', 'eseri',
    'risalesinde', 'risalesi', 'bolumunde', 'konuda', 'said', 'nursi',
    'bediuzzaman', 'ustad', 'hazretleri', 'efendi', 'bilgi', 'ver',
    'acikla', 'ozetle', 'geciyor',
    'dusunce', 'dusunceleri', 'dusuncelerine', 'dusuncesi', 'dusuncesine',
    'gorus', 'gorusu', 'gorusune', 'gorusleri', 'goruslerine',
    'fikri', 'fikrine', 'yaklasim', 'yaklasimi', 'bakis', 'bakisi',
    'acisindan',
  };

  static const Set<String> _inflectedSaidTokens = <String>{
    'said', 'saide', 'saidi', 'saidin', 'saidden', 'saidde', 'saidte',
  };

  static bool _isAuthorOrFillerToken(String token, List<String> stems) {
    if (conversationalFillerTokens.contains(token) ||
        stems.any(conversationalFillerTokens.contains)) {
      return true;
    }
    if (token.startsWith('nursi') ||
        token.startsWith('bediuzzaman') ||
        token.startsWith('ustad') ||
        token.startsWith('hazret') ||
        _inflectedSaidTokens.contains(token)) {
      return true;
    }
    return false;
  }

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
  /// and inflected author/honorific words (e.g. "said", "nursiye", "bediuzzamana",
  /// "ustada", "kitabinda", "anlatiyor") along with all of their stems only when at
  /// least one substantive term remains.
  Set<String> tokenizeCoreTerms(String raw) {
    final rawTokens = tokenize(raw);
    if (rawTokens.isEmpty) return const <String>{};
    final filtered = rawTokens
        .where((t) => !turkishStopwords.contains(t))
        .toList(growable: false);
    final chosen = filtered.isNotEmpty ? filtered : rawTokens;
    final core = <String>{};
    for (final tok in chosen) {
      final stems = expandTurkishStems(tok);
      if (_isAuthorOrFillerToken(tok, stems)) continue;
      core.addAll(stems);
    }
    if (core.isNotEmpty) return core;
    return tokenizeWithStems(raw);
  }

  /// Returns a filler- and author-name-stripped query string suitable for dense
  /// vector embedding, falling back to [normalize] when nothing substantive remains.
  String buildCoreSearchQuery(String raw) {
    final core = tokenizeCoreTerms(raw);
    if (core.isEmpty) return normalize(raw);
    return core.join(' ');
  }

  /// Deterministically maps common modern Turkish doctrinal queries to canonical
  /// ASCII-normalized Risale-i Nur / lügat terms for recall bridging.
  Set<String> expandConceptualRisaleTerms(String raw) {
    final norm = normalize(raw);
    if (norm.isEmpty) return const <String>{};
    final core = tokenizeCoreTerms(raw);
    bool hasAny(Iterable<String> roots) {
      for (final root in roots) {
        if (core.contains(root)) return true;
        if (root.length >= 4 && core.any((t) => t.startsWith(root))) {
          return true;
        }
      }
      return false;
    }

    final bridged = <String>{};
    if ((hasAny(const <String>['buyuk']) && hasAny(const <String>['gunah'])) ||
        hasAny(const <String>['kebair'])) {
      bridged.addAll(const <String>[
        'kebair', 'masiyet', 'fisk', 'takva', 'giybet', 'sirk', 'zulum',
      ]);
    } else if (hasAny(const <String>['gunah', 'haram'])) {
      bridged.addAll(const <String>[
        'kebair', 'masiyet', 'takva', 'istigfar', 'tevbe',
      ]);
    }
    if (hasAny(const <String>['sunnet'])) {
      bridged.addAll(const <String>[
        'sunnet', 'seniyye', 'muhabbetullah', 'ittiba', 'resul', 'ahmediye',
      ]);
    }
    if (hasAny(const <String>['olum', 'olmek', 'olunce'])) {
      bridged.addAll(const <String>[
        'mevt', 'kabir', 'berzah', 'beka', 'ahiret',
      ]);
    }
    if (hasAny(const <String>['kiyamet', 'ahiret', 'dirilis'])) {
      bridged.addAll(const <String>['hasir', 'ahiret', 'beka', 'mizan']);
    }
    if (hasAny(const <String>['kader', 'irade', 'ozgur'])) {
      bridged.addAll(const <String>['kader', 'cuzi', 'ihtiyari', 'kesb']);
    }
    if (hasAny(const <String>['ego', 'kibir', 'gurur', 'bencil'])) {
      bridged.addAll(const <String>[
        'ene', 'enaniyet', 'gurur', 'tevazu', 'ucub', 'riya',
      ]);
    }
    if (hasAny(const <String>['umutsuzluk', 'umitsizlik', 'karamsar'])) {
      bridged.addAll(const <String>['yeis', 'reca', 'umit', 'rahmet']);
    }
    if (hasAny(const <String>['kiskanclik', 'haset', 'hased', 'kin', 'dusmanlik'])) {
      bridged.addAll(const <String>['hased', 'adavat', 'uhuvvet', 'ihlas']);
    }
    if (hasAny(const <String>['dedikodu', 'giybet'])) {
      bridged.addAll(const <String>['giybet', 'uhuvvet']);
    }
    if (hasAny(const <String>['hastalik', 'hasta', 'sifa'])) {
      bridged.addAll(const <String>['hastalik', 'safi', 'sabir', 'sukur']);
    }
    if (hasAny(const <String>['genclik', 'nefis', 'sehvet'])) {
      bridged.addAll(const <String>[
        'genclik', 'heves', 'nefis', 'iffet', 'takva',
      ]);
    }
    if (hasAny(const <String>['sukur', 'nimet', 'bereket'])) {
      bridged.addAll(const <String>['sukur', 'nimet', 'munim', 'hamd', 'iktisat']);
    }
    if (hasAny(const <String>['ihlas', 'samimiyet', 'gosteris'])) {
      bridged.addAll(const <String>['ihlas', 'riya', 'uhuvvet', 'riza']);
    }
    if (hasAny(const <String>['dua', 'ibadet', 'namaz'])) {
      bridged.addAll(const <String>['dua', 'ubudiyet', 'namaz', 'salat']);
    }
    if (hasAny(const <String>['vesvese', 'takinti', 'kuruntu'])) {
      bridged.addAll(const <String>['vesvese', 'evham', 'vehim']);
    }
    if (hasAny(const <String>['evren', 'doga', 'tabiat', 'yaratilis', 'tesaduf'])) {
      bridged.addAll(const <String>[
        'kainat', 'tabiat', 'tevhid', 'sanat', 'esma',
      ]);
    }
    if (hasAny(const <String>['ask', 'sevgi', 'muhabbet'])) {
      bridged.addAll(const <String>['muhabbet', 'sevk', 'cemal', 'mahbub']);
    }
    if (hasAny(const <String>['zekat', 'faiz', 'israf', 'tasarruf'])) {
      bridged.addAll(const <String>[
        'zekat', 'riba', 'iktisat', 'israf', 'kanaat',
      ]);
    }
    return bridged;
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

  static const Set<String> _compoundNumberPrefixTokens = <String>{
    'on',
    'yirmi',
    'otuz',
    'kirk',
    'elli',
    'altmis',
    'yetmis',
    'seksen',
    'doksan',
    'yuz',
    'bin',
    'ten',
    'twenty',
    'thirty',
    'forty',
    'fifty',
    'sixty',
    'seventy',
    'eighty',
    'ninety',
    'hundred',
    'عشر',
    'عشرون',
    'ثلاثون',
    'اربعون',
    'خمسون',
    'ستون',
    'سبعون',
    'ثمانون',
    'تسعون',
  };

  static const Set<String> _arabicTeenSuffixTokens = <String>{
    'عشر',
    'عشرة',
  };

  static final RegExp _digitsOnlyRegex = RegExp(r'^\d+$');

  /// Matches [chapterPath] against required [chapterFilters] on strict `/` segment
  /// boundaries so e.g. `İkinci Mektup` never falsely matches `On İkinci Mektup`
  /// or `Yirmi İkinci Mektup`, and `2. Bâb` never matches `12. Bâb`.
  ///
  /// Each entry in [chapterFilters] is a required level (`AND`), while `|` inside
  /// an entry separates equivalent surface forms (`OR`, e.g. `'ikinci mektup|2 mektup'`).
  bool matchesChapterFilters(
    String chapterPath,
    List<String> chapterFilters,
  ) {
    if (chapterFilters.isEmpty) return true;
    final segments = chapterPath
        .split('/')
        .map(normalize)
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) return false;

    for (final rawGroup in chapterFilters) {
      final alternatives = rawGroup
          .split('|')
          .map(normalize)
          .where((a) => a.isNotEmpty)
          .toList(growable: false);
      if (alternatives.isEmpty) continue;

      var groupMatched = false;
      for (final seg in segments) {
        for (final alt in alternatives) {
          if (_segmentMatchesChapterAlternative(seg, alt)) {
            groupMatched = true;
            break;
          }
        }
        if (groupMatched) break;
      }
      if (!groupMatched) return false;
    }
    return true;
  }

  bool _segmentMatchesChapterAlternative(String seg, String alt) {
    if (seg == alt || seg.startsWith('$alt ')) {
      if (seg.startsWith('$alt ')) {
        final trailingFirst = seg.substring(alt.length + 1).split(' ').first;
        if (_arabicTeenSuffixTokens.contains(trailingFirst)) {
          return false;
        }
      }
      return true;
    }

    final segTokens = seg.split(' ');
    final altTokens = alt.split(' ');
    if (altTokens.isEmpty || segTokens.length < altTokens.length) {
      return false;
    }

    for (var start = 1; start <= segTokens.length - altTokens.length; start++) {
      var allEqual = true;
      for (var j = 0; j < altTokens.length; j++) {
        if (segTokens[start + j] != altTokens[j]) {
          allEqual = false;
          break;
        }
      }
      if (!allEqual) continue;

      final prevToken = segTokens[start - 1];
      if (_compoundNumberPrefixTokens.contains(prevToken) ||
          _digitsOnlyRegex.hasMatch(prevToken)) {
        continue;
      }
      final afterIdx = start + altTokens.length;
      if (afterIdx < segTokens.length &&
          _arabicTeenSuffixTokens.contains(segTokens[afterIdx])) {
        continue;
      }
      return true;
    }
    return false;
  }
}
