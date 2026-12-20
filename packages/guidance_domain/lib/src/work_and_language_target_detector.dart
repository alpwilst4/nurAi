/// Pure-Dart deterministic detector mapping user queries to target Risale-i Nur
/// `work_id`s (covering all 53 works in the v3 corpus) and preferred language (`tr`/`ar`/`en`).
final class RetrievalTarget {
  const RetrievalTarget({
    this.workIds = const <String>{},
    this.preferredLangCode = 'tr',
    this.explicitOriginalScriptRequested = false,
  });

  final Set<String> workIds;
  final String? preferredLangCode;
  final bool explicitOriginalScriptRequested;
}

final class _WorkAliasRule {
  const _WorkAliasRule(this.workId, this.aliases);

  final String workId;
  final List<String> aliases;
}

final class WorkAndLanguageTargetDetector {
  const WorkAndLanguageTargetDetector();

  static final RegExp _arabicChars = RegExp(r'[\u0600-\u06FF]');
  static final RegExp _latinLetters = RegExp(r'[a-zA-ZçğıöşüÇĞİÖŞÜâîûÂÎÛ]');
  static final RegExp _turkishSpecificChars = RegExp(r'[çğıöşüÇĞİÖŞÜâîûÂÎÛ]');
  static final RegExp _apostrophes = RegExp(r"[’‘'`´]");
  static final RegExp _nonAlnum = RegExp(r'[^a-z0-9\u0600-\u06FF\s]');
  static final RegExp _multiSpace = RegExp(r'\s+');

  static const Set<String> _arabicOnlyWorkIds = <String>{
    'WORK-SIRE-ZATIYE',
    'WORK-MELAHIK-LAHIKALAR',
  };

  static const Set<String> _englishOnlyWorkIds = <String>{
    'WORK-GLEAMS-OF-TRUTH',
  };

  static const List<String> _explicitArabicPhrases = <String>[
    'arapca asli',
    'arapca metin',
    'arapca metn',
    'arapcasi',
    'arapcasinda',
    'orijinal arapca',
    'arabic original',
    'in arabic',
  ];

  static const List<String> _explicitEnglishPhrases = <String>[
    'ingilizce metin',
    'ingilizcesi',
    'ingilizcesinde',
    'in english',
    'english translation',
  ];

  static const Set<String> _englishStopwords = <String>{
    'what', 'how', 'why', 'does', 'did', 'said', 'about', 'explain', 'meaning',
    'patience', 'despair', 'trust', 'hope', 'god', 'allah', 'belief', 'faith',
    'soul', 'heart', 'sickness', 'sick', 'death', 'hereunder', 'hereafter',
    'resurrection', 'sincerity', 'brotherhood', 'frugality', 'gratitude',
    'where', 'which', 'tell', 'from', 'with', 'that', 'this', 'your', 'please',
  };

  static const Set<String> _turkishHintWords = <String>{
    've', 'ile', 'icin', 'nedir', 'nasil', 'neden', 'nicin', 'ne', 'diyor',
    'anlat', 'anlatiyor', 'acikla', 'aciklar', 'misin', 'musun', 'hakkinda',
    'konusunda', 'kitabinda', 'eserinde', 'risalesinde', 'sabir', 'yeis',
    'umutsuzluk', 'tevekkul', 'sukur', 'ihlas', 'uhuvvet', 'hastalik',
  };

  static const List<_WorkAliasRule> _workRules = <_WorkAliasRule>[
    _WorkAliasRule('WORK-SOZLER', <String>[
      'sozler', 'the words', 'الكلمات', 'birinci soz', 'ikinci soz',
      'ucuncu soz', 'dorduncu soz', 'besinci soz', 'altinci soz',
      'yedinci soz', 'sekizinci soz', 'dokuzuncu soz', 'onuncu soz',
      'on birinci soz', 'on ikinci soz', 'on ucuncu soz', 'on dorduncu soz',
      'on besinci soz', 'on altinci soz', 'on yedinci soz', 'on sekizinci soz',
      'on dokuzuncu soz', 'yirminci soz', 'yirmi birinci soz',
      'yirmi ikinci soz', 'yirmi ucuncu soz', 'yirmi dorduncu soz',
      'yirmi besinci soz', 'yirmi altinci soz', 'yirmi yedinci soz',
      'yirmi sekizinci soz', 'yirmi dokuzuncu soz', 'otuzuncu soz',
      'otuz birinci soz', 'otuz ikinci soz', 'otuz ucuncu soz',
      'hasir risalesi',
    ]),
    _WorkAliasRule('WORK-MEKTUBAT', <String>[
      'mektubat', 'the letters', 'المكتوبات',
    ]),
    _WorkAliasRule('WORK-LEM-ALAR', <String>[
      'lemalar', 'the flashes', 'اللمعات', 'yirmi birinci lema',
      'yirmi besinci lema', 'on dokuzuncu lema',
    ]),
    _WorkAliasRule('WORK-SUALAR', <String>[
      'sualar', 'the rays', 'الشعاعات', 'yedinci sua', 'on birinci sua',
    ]),
    _WorkAliasRule('WORK-MESNEVI-I-NURIYE', <String>[
      'mesnevi-i nuriye', 'mesnevii nuriye', 'mesnevi nuriye', 'mesnevi',
      'المثنوي النوري', 'al mathnawi', 'mathnawi',
    ]),
    _WorkAliasRule('WORK-I-SARAT-UL-I-CAZ', <String>[
      'isaratul icaz', 'isarat ul icaz', 'isaratulicaz',
      'signs of miraculousness', 'إشارات الإعجاز', 'اشارات الاعجاز',
    ]),
    _WorkAliasRule('WORK-TALIKAT', <String>[
      'talikat', 'bir mantik saheseri', 'التعليقات',
    ]),
    _WorkAliasRule('WORK-BUYUK-CEVSEN', <String>[
      'buyuk cevsen', 'cevsenul kebir', 'cevsen ul kebir', 'cevsen', 'الجوشن',
    ]),
    _WorkAliasRule('WORK-CELCELUTIYE', <String>[
      'celcelutiye', 'celcelutiyye', 'الجلجلوتية',
    ]),
    _WorkAliasRule('WORK-SIRE-ZATIYE', <String>[
      'sire-i zatiye', 'sirei zatiye', 'sire zatiye', 'سيرة ذاتية',
    ]),
    _WorkAliasRule('WORK-MELAHIK-LAHIKALAR', <String>[
      'melahik', 'الملاحق',
    ]),
    _WorkAliasRule('WORK-GLEAMS-OF-TRUTH', <String>[
      'gleams of truth', 'hakikat cekirdekleri', 'lemaat',
    ]),
    _WorkAliasRule('WORK-ASA-YI-MUSA', <String>[
      'asa-yi musa', 'asayi musa', 'asa yi musa', 'staff of moses', 'عصا موسى',
    ]),
    _WorkAliasRule('WORK-ASAR-I-BEDIIYE', <String>[
      'asar-i bediiye', 'asari bediiye', 'asar i bediiye', 'آثار بديعية',
    ]),
    _WorkAliasRule('WORK-AYET-UL-KUBRA', <String>[
      'ayet-ul kubra', 'ayetul kubra', 'ayet ul kubra', 'supreme sign',
      'الآية الكبرى',
    ]),
    _WorkAliasRule('WORK-BARLA-LAHIKASI', <String>[
      'barla lahikasi', 'barla letters', 'ملحق بارلا',
    ]),
    _WorkAliasRule('WORK-KASTAMONU-LAHIKASI', <String>[
      'kastamonu lahikasi', 'kastamonu',
    ]),
    _WorkAliasRule('WORK-EMIRDAG-LAHIKASI', <String>[
      'emirdag lahikasi', 'emirdag',
    ]),
    _WorkAliasRule('WORK-TARIHCE-I-HAYAT', <String>[
      'tarihce-i hayat', 'tarihcei hayat', 'tarihce i hayat', 'biography',
    ]),
    _WorkAliasRule('WORK-SIKKE-I-TASDIK-I-GAYBI', <String>[
      'sikke-i tasdik-i gaybi', 'sikkei tasdiki gaybi', 'sikke-i tasdik',
      'sikkei tasdik', 'tasdiki gaybi',
    ]),
    _WorkAliasRule('WORK-HASTALAR-RISALESI', <String>[
      'hastalar risalesi', 'message for the sick', 'رسالة المرضى',
    ]),
    _WorkAliasRule('WORK-UHUVVET-RISALESI', <String>[
      'uhuvvet risalesi', 'yirmi ikinci mektup', 'brotherhood', 'رسالة الأخوة',
    ]),
    _WorkAliasRule('WORK-I-HLAS-RISALESI', <String>[
      'ihlas risalesi', 'sincerity', 'رسالة الإخلاص',
    ]),
    _WorkAliasRule('WORK-RAMAZAN-I-KTISAD-VE-SUKUR-RISALELERI', <String>[
      'ramazan risalesi', 'iktisat risalesi', 'sukur risalesi',
      'ramazan iktisad', 'iktisad ve sukur', 'on dokuzuncu lema',
      'fasting', 'frugality',
    ]),
    _WorkAliasRule('WORK-I-MAN-KUFUR-MUVAZENELERI', <String>[
      'iman ve kufur muvazeneleri', 'iman kufur muvazeneleri',
      'iman ve kufur',
    ]),
    _WorkAliasRule('WORK-MUHAKEMAT', <String>[
      'muhakemat', 'reasonings', 'المحاكمات',
    ]),
    _WorkAliasRule('WORK-MUNAZARAT', <String>[
      'munazarat', 'المناظرات',
    ]),
    _WorkAliasRule('WORK-SUNUHAT', <String>[
      'sunuhat', 'السنوحات',
    ]),
    _WorkAliasRule('WORK-TULUAT', <String>[
      'tuluat',
    ]),
    _WorkAliasRule('WORK-I-SARAT', <String>[
      'isarat risalesi',
    ]),
    _WorkAliasRule('WORK-HUTBE-I-SAMIYE', <String>[
      'hutbe-i samiye', 'hutbei samiye', 'hutbe i samiye',
      'damascus sermon', 'الخطبة الشامية',
    ]),
    _WorkAliasRule('WORK-HUTUVAT-I-SITTE', <String>[
      'hutuvat-i sitte', 'hutuvati sitte', 'hutuvat i sitte', 'الخطوات الست',
    ]),
    _WorkAliasRule('WORK-DIVAN-I-HARB-I-ORFI', <String>[
      'divan-i harb-i orfi', 'divani harbi orfi', 'divan-i harb',
      'divani harb',
    ]),
    _WorkAliasRule('WORK-GENCLIK-REHBERI', <String>[
      'genclik rehberi', 'guide for youth', 'مرشد الشباب',
    ]),
    _WorkAliasRule('WORK-HANIMLAR-REHBERI', <String>[
      'hanimlar rehberi', 'guide for women',
    ]),
    _WorkAliasRule('WORK-HIZMET-REHBERI', <String>[
      'hizmet rehberi',
    ]),
    _WorkAliasRule('WORK-KUCUK-SOZLER', <String>[
      'kucuk sozler', 'short words',
    ]),
    _WorkAliasRule('WORK-MEYVE-RISALESI', <String>[
      'meyve risalesi', 'fruits of belief',
    ]),
    _WorkAliasRule('WORK-NUR-CESMESI', <String>[
      'nur cesmesi',
    ]),
    _WorkAliasRule('WORK-NUR-UN-I-LK-KAPISI', <String>[
      'nurun ilk kapisi', 'nur un ilk kapisi',
    ]),
    _WorkAliasRule('WORK-SAYKAL-UL-I-SLAM', <String>[
      'saykal-ul islam', 'saykalul islam', 'saykal ul islam', 'صيقل الإسلام',
    ]),
    _WorkAliasRule('WORK-I-CTIHAD-RISALESI', <String>[
      'ictihad risalesi', 'yirmi yedinci soz',
    ]),
    _WorkAliasRule('WORK-ENE-VE-ZERRE-RISALESI', <String>[
      'ene ve zerre risalesi', 'ene ve zerre', 'ene risalesi',
    ]),
    _WorkAliasRule('WORK-DELAILUL-NUR', <String>[
      'delailun nur', 'delailul nur', 'delail un nur',
    ]),
    _WorkAliasRule('WORK-EVRAD-I-KUDSIYE', <String>[
      'evrad-i kudsiye', 'evradi kudsiye', 'evrad i kudsiye',
    ]),
    _WorkAliasRule('WORK-HULASATUL-HULASA', <String>[
      'hulasatul hulasa', 'hulasat ul hulasa',
    ]),
    _WorkAliasRule('WORK-ISMI-AZAM-DUASI', <String>[
      'ismi azam duasi', 'ism-i azam duasi',
    ]),
    _WorkAliasRule('WORK-TERCUMANI-ISMI-AZAM-DUASI', <String>[
      'tercumani ismi azam', 'tercuman-i ismi azam',
    ]),
    _WorkAliasRule('WORK-LATIF-NUKTELER', <String>[
      'latif nukteler',
    ]),
    _WorkAliasRule('WORK-MUNACATUL-KURAN-DUASI', <String>[
      'munacatul kuran', 'munacat-ul kuran', 'munacat ul kuran',
    ]),
    _WorkAliasRule('WORK-SEKINE-DUASI', <String>[
      'sekine duasi',
    ]),
    _WorkAliasRule('WORK-TAHMIDIYE-DUASI', <String>[
      'tahmidiye duasi', 'tahmidiye',
    ]),
    _WorkAliasRule('WORK-VEYSEL-KARANI-MUNACATI', <String>[
      'veysel karani munacati', 'veysel karani',
    ]),
  ];

  RetrievalTarget detect(String rawQuery) {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return const RetrievalTarget();

    final normalized = _normalize(trimmed);
    final workIds = _detectWorkIds(normalized);

    final arabicCount = _arabicChars.allMatches(trimmed).length;
    final latinCount = _latinLetters.allMatches(trimmed).length;
    final totalLetters = arabicCount + latinCount;
    final isArabicQuery =
        totalLetters > 0 && (arabicCount / totalLetters) >= 0.30;

    final wantsArabic =
        _explicitArabicPhrases.any((phrase) => normalized.contains(phrase));
    final wantsEnglish =
        _explicitEnglishPhrases.any((phrase) => normalized.contains(phrase));

    String? preferredLang = 'tr';
    var explicitOriginal = false;

    if (wantsArabic) {
      preferredLang = 'ar';
      explicitOriginal = true;
    } else if (wantsEnglish) {
      preferredLang = 'en';
      explicitOriginal = true;
    } else if (isArabicQuery) {
      preferredLang = 'ar';
    } else if (_looksEnglishQuery(trimmed, normalized)) {
      preferredLang = 'en';
    } else if (workIds.isNotEmpty) {
      if (workIds.every(_arabicOnlyWorkIds.contains)) {
        preferredLang = 'ar';
      } else if (workIds.every(_englishOnlyWorkIds.contains)) {
        preferredLang = 'en';
      }
    }

    return RetrievalTarget(
      workIds: workIds,
      preferredLangCode: preferredLang,
      explicitOriginalScriptRequested: explicitOriginal,
    );
  }

  Set<String> _detectWorkIds(String normalized) {
    if (normalized.isEmpty) return const <String>{};
    final matched = <String>{};
    for (final rule in _workRules) {
      for (final rawAlias in rule.aliases) {
        final alias = _normalize(rawAlias);
        if (alias.isEmpty) continue;
        if (_matchesAlias(normalized, alias)) {
          matched.add(rule.workId);
          break;
        }
      }
    }
    // Avoid pulling in parent WORK-SOZLER when user explicitly asked for a
    // specific small treatise like "Küçük Sözler" or "Ene ve Zerre".
    if (matched.contains('WORK-KUCUK-SOZLER')) {
      matched.remove('WORK-SOZLER');
    }
    if (matched.contains('WORK-ENE-VE-ZERRE-RISALESI') &&
        !normalized.contains('soz')) {
      matched.remove('WORK-SOZLER');
    }
    return Set<String>.unmodifiable(matched);
  }

  bool _matchesAlias(String normalizedQuery, String alias) {
    if (_arabicChars.hasMatch(alias)) {
      return normalizedQuery.contains(alias);
    }
    final escaped = RegExp.escape(alias);
    final pattern = RegExp(
      '(?:^|\\s)$escaped(?:da|de|ta|te|dan|den|tan|ten|i|u|in|un|yi|yu|nin|nun|nda|nde|ndan|nden)?(?:\$|\\s)',
    );
    return pattern.hasMatch(normalizedQuery);
  }

  bool _looksEnglishQuery(String raw, String normalized) {
    if (_turkishSpecificChars.hasMatch(raw)) return false;
    final tokens = normalized.split(' ').where((t) => t.isNotEmpty).toSet();
    if (tokens.isEmpty) return false;
    if (tokens.any(_turkishHintWords.contains)) return false;
    final englishHits = tokens.where(_englishStopwords.contains).length;
    return englishHits >= 2;
  }

  static String _normalize(String raw) {
    return raw
        .replaceAll(RegExp(r'[\u0640\u064B-\u065F\u0670]'), '')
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
