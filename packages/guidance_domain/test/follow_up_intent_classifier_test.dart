import 'package:guidance_domain/guidance_domain.dart';
import 'package:test/test.dart';

void main() {
  const classifier = FollowUpIntentClassifier();

  test('detects elaborate intent for Turkish deepening follow-ups', () {
    for (final phrase in const <String>[
      'daha detaylı açıklar mısın',
      'Bunu biraz daha açar mısın?',
      'Devamını anlatır mısın',
      'Neden böyle diyor, biraz daha anlat',
      'Örnek ver',
    ]) {
      final intent = classifier.classify(
        userText: phrase,
        hasPriorPassages: true,
        isNewTopic: false,
      );
      expect(intent, equals(FollowUpIntent.elaborate), reason: phrase);
    }
  });

  test('detects moreSources intent for requests asking for different passages', () {
    for (final phrase in const <String>[
      'Başka pasaj var mı?',
      'Farklı kaynaklardan da gösterir misin?',
      'Diğer risalelerde bu konuda başka ne diyor?',
    ]) {
      final intent = classifier.classify(
        userText: phrase,
        hasPriorPassages: true,
        isNewTopic: false,
      );
      expect(intent, equals(FollowUpIntent.moreSources), reason: phrase);
    }
  });

  test('detects simplify intent for plain-Turkish requests', () {
    for (final phrase in const <String>[
      'Anlamadım, daha sade anlatır mısın?',
      'Basitçe özetle',
      'Bu bölüm ne demek istiyor?',
    ]) {
      final intent = classifier.classify(
        userText: phrase,
        hasPriorPassages: true,
        isNewTopic: false,
      );
      expect(intent, equals(FollowUpIntent.simplify), reason: phrase);
    }
  });

  test('returns standard on first turn or brand-new topic and respects explicitIntent', () {
    expect(
      classifier.classify(
        userText: 'daha detaylı açıklar mısın',
        hasPriorPassages: false,
        isNewTopic: false,
      ),
      equals(FollowUpIntent.standard),
    );
    expect(
      classifier.classify(
        userText: 'Geçim sıkıntısı yaşıyorum, daha detaylı anlat',
        hasPriorPassages: true,
        isNewTopic: true,
      ),
      equals(FollowUpIntent.standard),
    );
    expect(
      classifier.classify(
        userText: 'Devam',
        hasPriorPassages: true,
        isNewTopic: false,
        explicitIntent: FollowUpIntent.moreSources,
      ),
      equals(FollowUpIntent.moreSources),
    );
  });
}
