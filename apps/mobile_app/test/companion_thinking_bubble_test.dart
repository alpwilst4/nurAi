// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:nurai_mobile/features/guidance/companion_thinking_bubble.dart';
import 'package:nurai_mobile/features/guidance/guidance_page.dart';

void main() {
  testWidgets(
    'CompanionThinkingBubble displays matched works, rotates warm Turkish messages over time, updates ETA, and cancels timer on dispose',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CompanionThinkingBubble(
              stage: GuidanceProgressStage.searching,
              estimatedSeconds: 18,
              matchedWorkTitles: <String>['Hastalar Risalesi', 'Sözler'],
              matchedPassageCount: 5,
            ),
          ),
        ),
      );

      // t = 0s: initial searching message + ETA + matched work chips
      expect(find.byKey(const Key('companion_thinking_bubble')), findsOneWidget);
      expect(find.textContaining('Tahmini ~18 sn'), findsOneWidget);
      expect(find.textContaining('külliyatta ilgili bölümlere'), findsOneWidget);
      expect(find.text('Hastalar Risalesi'), findsOneWidget);

      // Advance to t = 5s -> shows real found works composing message + elapsed counter
      await tester.pump(const Duration(seconds: 5));
      expect(find.textContaining('5 sn geçti'), findsOneWidget);
      expect(find.textContaining('Hastalar Risalesi, Sözler'), findsOneWidget);

      // Advance to t = 11s -> switches to Bediüzzaman plain-Turkish message
      await tester.pump(const Duration(seconds: 6));
      expect(find.textContaining('11 sn geçti'), findsOneWidget);
      expect(find.textContaining('sade Türkçesiyle düzenliyorum'), findsOneWidget);

      // Advance to t = 18s -> switches to honest local-processing notice
      await tester.pump(const Duration(seconds: 7));
      expect(find.textContaining('18 sn geçti'), findsOneWidget);
      expect(find.textContaining('biraz uzun sürebiliyor'), findsOneWidget);

      // Advance past ETA + 3s (t = 23s) -> shows reassuring late-stage message & ETA cue
      await tester.pump(const Duration(seconds: 5));
      expect(find.textContaining('Biraz uzun sürüyor · 23 sn geçti'), findsOneWidget);
      expect(find.textContaining('Son doğrulamaları'), findsOneWidget);

      // Dispose cleanly -> zero pending timers remain
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'sanitizeCompanionProse replaces inflected raw passage IDs naturally without dangling suffixes',
    () {
      const sample =
          'Bediüzzaman şöyle diyor (TR-SOZLER-00002). [TR-HASTALAR-RISALESI-00009]’da sabır anlatılır. '
          'İçin daraldığında [TR-HASTALAR-RISALESI-00033]\'te geçtiği gibi bakabilirsin ([TR-SOZLER-00001]).';
      final cleaned = sanitizeCompanionProse(sample);
      expect(cleaned, isNot(contains('TR-')));
      expect(cleaned, isNot(contains('()')));
      expect(cleaned, isNot(contains('’da')));
      expect(cleaned, contains('Bediüzzaman şöyle diyor.'));
      expect(cleaned, contains('Bu bölümde sabır anlatılır.'));
      expect(cleaned, contains('bu bölümde geçtiği gibi bakabilirsin.'));
    },
  );

  testWidgets(
    'CompanionThinkingBubble shows selected Extra High reasoning badge and deep-thinking notice',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CompanionThinkingBubble(
              stage: GuidanceProgressStage.composing,
              estimatedSeconds: 58,
              reasoningEffort: ReasoningEffort.extraHigh,
              matchedWorkTitles: <String>['Hastalar Risalesi'],
              matchedPassageCount: 5,
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('thinking_effort_badge')), findsOneWidget);
      expect(find.text('Extra High'), findsOneWidget);

      await tester.pump(const Duration(seconds: 16));
      expect(find.textContaining('Derin anlatım (Extra High)'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
