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

  Set<String> tokenize(String raw) {
    final norm = normalize(raw);
    if (norm.isEmpty) return const <String>{};
    return norm
        .split(' ')
        .where((token) => token.length >= 2)
        .toSet();
  }
}
