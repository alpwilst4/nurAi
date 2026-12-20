/// Pure-Dart instant responder for pure greetings, how-are-you, gratitude,
/// farewell, and identity questions — returning a warm reply in Said Nursî's
/// brotherly hitabet in < 1 ms with zero database, vector, or LLM latency.
///
/// Strictly refuses to short-circuit if the message carries any topical,
/// emotional, numbered-chapter, or question content beyond pure social exchange.
final class SocialGreetingResponder {
  const SocialGreetingResponder();

  static final RegExp _apostrophes = RegExp(r"[’‘'`´]");
  static final RegExp _nonAlnum = RegExp(r'[^a-z0-9\s]');
  static final RegExp _multiSpace = RegExp(r'\s+');
  static final RegExp _digitRegex = RegExp(r'\d');

  static const Set<String> _pureSocialTokens = <String>{
    // Islamic greetings
    'selam', 'selamun', 'aleykum', 'selamunaleykum', 'esselamu', 'sa', 's',
    'a', 'slm', 'aleykumselam', 've',
    // General greetings & polite openers
    'merhaba', 'merhabalar', 'mrb', 'gunaydin', 'tunaydin', 'iyi', 'hayirli',
    'sabahlar', 'gunler', 'aksamlar', 'geceler', 'cumalar', 'hos', 'bulduk',
    'geldin', 'geldik', 'hey', 'hi', 'hello', 'kolay', 'gelsin', 'canim',
    'kardesim', 'dostum', 'aziz', 'hocam', 'efendim', 'abi', 'abla', 'usta',
    // How-are-you tokens
    'nasilsin', 'nasilsiniz', 'naber', 'ne', 'haber', 'keyifler', 'keyfin',
    'nasil', 'iyiyim', 'hamdolsun', 'elhamdulillah', 'sukur', 'sen', 'siz',
    'ya', 'senin', 'bugun', 'orasi', 'durumlar', 'hal', 'hatir', 'vakitler',
    // Gratitude & acknowledgment
    'tesekkur', 'tesekkurler', 'ederim', 'ediyorum', 'cok', 'sag', 'ol',
    'sagol', 'sagolasin', 'sagolun', 'eyvallah', 'eyv', 'allah', 'razi',
    'olsun', 'harika', 'guzel', 'tamam', 'tmm', 'anladim', 'peki', 'olur',
    'aynen', 'eksik', 'olma', 'emegine', 'saglik', 'eline', 'gonlune',
    // Farewell
    'gorusuruz', 'hosca', 'kal', 'kalin', 'hoscakal', 'allaha', 'emanet',
    'kendine', 'bak', 'bakin', 'bay', 'bye', 'gule', 'allahaismarladik',
    // Identity / self-intro
    'kimsin', 'nesin', 'adin', 'ismi', 'ismin', 'nedir', 'yapabilirsin',
    'yardimci', 'olabilirsin', 'neler', 'yapiyorsun', 'neymis',
  };

  static const List<String> _leadingGreetingPrefixes = <String>[
    'esselamu aleykum',
    'selamun aleykum',
    'selamunaleykum',
    'hayirli sabahlar',
    'hayirli gunler',
    'hayirli aksamlar',
    'hayirli geceler',
    'hayirli cumalar',
    'iyi sabahlar',
    'iyi gunler',
    'iyi aksamlar',
    'iyi geceler',
    'kolay gelsin',
    'merhabalar',
    'merhaba',
    'gunaydin',
    'tunaydin',
    'selam',
    'slm',
    'mrb',
    'sa',
    'hey',
    'hi',
    'hello',
  ];

  static const List<String> _islamicGreetingReplies = <String>[
    'Aleyküm selam kardeşim, hoş geldin. Gönlüne bir ferahlık, zihnine bir ışık olsun bu sohbet. Bugün neyi konuşmak, hangi meseleyi tefekkür etmek istersin?',
    'Ve aleyküm selam aziz dostum. Kapımız da gönlümüz de açık. Aklına takılan bir soru, okumak istediğin bir bölüm yahut içini dökmek istediğin bir hâl varsa buyur, birlikte bakalım.',
    'Aleyküm selam. Bereketli ve huzurlu bir vakit dilerim. Bir söz, bir mektup yahut hayatın içinden bir dert… nereden başlamak istersen ben buradayım.',
    'Aleyküm selam kardeşim. Hoş safalar getirdin; hangi kapıyı aralamak, hangi hakikati konuşmak istersen dinliyorum.',
  ];

  static const List<String> _howAreYouReplies = <String>[
    'Elhamdülillah, seninle sohbet etmeye hazır ve şevkliyim kardeşim. Asıl sen nasılsın, gönlün ve hâlin nasıl?',
    'Çok şükür iyiyim dostum; güzel bir tefekkür ve muhabbet için buradayım. Senin günün nasıl geçiyor?',
    'Hamdolsun, iyiyim ve dinliyorum. Bugün gönlünden geçenleri, merak ettiğin meseleleri ya da okumak istediğin yerleri paylaşabilirsin.',
  ];

  static const List<String> _generalGreetingReplies = <String>[
    'Merhaba kardeşim, hoş geldin. Bugün aklını meşgul eden bir soru mu var, yoksa bir eserden birlikte birkaç hakikat mi okuyalım?',
    'Hoş geldin aziz dostum. Sükûnetle konuşabileceğin bir yerdesin; ister hayatın içinden bir meseleyi aç, ister bir bölümü birlikte tefekkür edelim.',
    'Merhaba. Vaktin hayırlı olsun. Neyi merak ediyor, neyi konuşmak istiyorsan doğrudan yazabilirsin.',
  ];

  static const List<String> _gratitudeReplies = <String>[
    'Allah senden de razı olsun kardeşim. Kalbine bir parça ferahlık, zihnine bir berraklık düştüyse ne mutlu. Başka bir mesele olursa buradayım.',
    'Rica ederim dostum, ne demek. Gönlüne sinen, tefekkürünü açan başka bir yer yahut soru olursa dilediğin an yazabilirsin.',
    'Güzel niyetin için ben teşekkür ederim. İstediğin vakit devam edebilir, yeni bir bölüm ya da soruyla sohbeti açabiliriz.',
  ];

  static const List<String> _farewellReplies = <String>[
    'Allah’a emanet ol kardeşim. Gönlün ferah, yolun açık olsun; dilediğin vakit yine buradayım.',
    'Hoşça kal aziz dostum. Hayırlı, bereketli vakitler dilerim; ne zaman konuşmak istersen bekliyorum.',
    'Selametle kal. Allah kalbine sükûnet, işlerine kolaylık versin; yine görüşürüz.',
  ];

  static const List<String> _identityReplies = <String>[
    'Ben NurAI kardeşim; Risale-i Nur’un nurani bakış açısını ve hitabetini seninle paylaşan bir sohbet ve tefekkür arkadaşıyım. İstediğin bir bölümü birlikte açabilir, anlamadığın bir ifadeyi duru Türkçeyle konuşabilir, karışık seçkiler isteyebilir ya da hayatın içinden sorularını paylaşabilirsin.',
    'Risale-i Nur külliyatından beslenen bir sohbet arkadaşınım. İster bir mektubu ya da sözü inceleyelim, ister zorlandığın bir günü konuşalım, ister birkaç güzel pasaj seçelim; buyur, nasıl yardımcı olayım?',
    'Gönlündeki sorulara ve tefekkür arayışına Risale-i Nur’un hikmetiyle eşlik etmek için buradayım. Doğrudan bir soru sorabilir, belli bir eseri açabilir veya dertleşebilirsin.',
  ];

  /// Returns an instant warm reply if [userText] is purely a social greeting,
  /// how-are-you, gratitude, farewell, or identity turn; otherwise returns `null`.
  String? tryRespondInstant({
    required String userText,
    required int turnCount,
  }) {
    final normalized = _normalize(userText);
    if (normalized.isEmpty || _digitRegex.hasMatch(normalized)) {
      return null;
    }
    final tokens = normalized.split(' ').where((t) => t.isNotEmpty).toList();
    if (tokens.isEmpty || tokens.length > 7) {
      return null;
    }
    // Strict pure-social guard: any unknown/topical/emotional token disables fast-path.
    for (final token in tokens) {
      if (!_pureSocialTokens.contains(token)) {
        return null;
      }
    }

    final List<String> pool;
    if (_containsAnyPhrase(normalized, const <String>[
          'kimsin',
          'nesin',
          'adin ne',
          'ismin ne',
          'ne yapabilirsin',
          'nasil yardimci',
          'neler yapiyorsun',
        ])) {
      pool = _identityReplies;
    } else if (_containsAnyPhrase(normalized, const <String>[
          'gorusuruz',
          'hosca kal',
          'hoscakal',
          'allaha emanet',
          'allahaismarladik',
          'kendine iyi bak',
          'gule gule',
          'bay',
          'bye',
        ])) {
      pool = _farewellReplies;
    } else if (_containsAnyPhrase(normalized, const <String>[
          'nasilsin',
          'nasilsiniz',
          'naber',
          'ne haber',
          'keyifler nasil',
          'keyfin nasil',
          'hal hatir',
          'durumlar nasil',
        ])) {
      pool = _howAreYouReplies;
    } else if (_containsAnyPhrase(normalized, const <String>[
          'tesekkur',
          'sag ol',
          'sagol',
          'sagolasin',
          'eyvallah',
          'eyv',
          'allah razi olsun',
          'razi olsun',
          'emegine saglik',
          'eline saglik',
          'harika',
          'cok guzel',
          'tamam',
          'tmm',
          'anladim',
          'peki',
        ])) {
      pool = _gratitudeReplies;
    } else if (_containsAnyPhrase(normalized, const <String>[
          'selam',
          'selamun aleykum',
          'selamunaleykum',
          'esselamu aleykum',
          'aleykumselam',
          'slm',
          'sa',
          's a',
        ])) {
      pool = _islamicGreetingReplies;
    } else if (_containsAnyPhrase(normalized, const <String>[
          'merhaba',
          'mrb',
          'gunaydin',
          'tunaydin',
          'iyi gunler',
          'iyi aksamlar',
          'iyi geceler',
          'hayirli sabahlar',
          'hayirli gunler',
          'hayirli aksamlar',
          'hayirli geceler',
          'hayirli cumalar',
          'hos bulduk',
          'kolay gelsin',
          'hey',
          'hi',
          'hello',
        ])) {
      pool = _generalGreetingReplies;
    } else {
      return null;
    }

    final idx = (turnCount + _stableHash(normalized)) % pool.length;
    return pool[idx];
  }

  /// Strips a leading greeting prefix (e.g. `"Selamün aleyküm, 2. Mektup'tan bahset"`
  /// -> `"2. Mektup'tan bahset"`) only when substantive text follows.
  String stripLeadingGreeting(String userText) {
    final trimmed = userText.trim();
    if (trimmed.isEmpty) return trimmed;
    final lower = trimmed
        .replaceAll('İ', 'i')
        .replaceAll('I', 'i')
        .replaceAll('ı', 'i')
        .toLowerCase()
        .replaceAll('â', 'a')
        .replaceAll('î', 'i')
        .replaceAll('û', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ö', 'o')
        .replaceAll('ç', 'c')
        .replaceAll('ş', 's')
        .replaceAll('ğ', 'g');

    for (final prefix in _leadingGreetingPrefixes) {
      if (!lower.startsWith(prefix)) continue;
      if (trimmed.length <= prefix.length) return trimmed;
      final boundaryChar = trimmed[prefix.length];
      final isWordBoundary =
          RegExp(r'[\s,.:;!?—\-]').hasMatch(boundaryChar);
      if (!isWordBoundary) continue;

      final remainder = trimmed
          .substring(prefix.length)
          .replaceFirst(RegExp(r'^[\s,.:;!?—\-]+'), '')
          .trim();
      // Only strip if meaningful text remains (at least 3 chars).
      if (remainder.length >= 3) {
        return remainder;
      }
    }
    return trimmed;
  }

  static bool _containsAnyPhrase(String normalized, List<String> phrases) {
    for (final phrase in phrases) {
      final pattern = RegExp('(?:^|\\s)${RegExp.escape(phrase)}(?:\$|\\s)');
      if (pattern.hasMatch(normalized)) return true;
    }
    return false;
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

  static int _stableHash(String text) {
    var hash = 0x811C9DC5;
    for (final unit in text.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash;
  }
}
