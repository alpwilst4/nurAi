import 'dart:async';

import 'package:core_domain/core_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/main.dart';
import 'package:nurai_mobile/services/app_endpoints_config.dart';

final class _ControllableInferenceEngine
    implements ConversationalInferenceEnginePort {
  final List<({String prompt, Completer<Result<String, DomainFailure>> completer})>
      calls = <({String prompt, Completer<Result<String, DomainFailure>> completer})>[];

  int get callCount => calls.length;

  void completeAt(int index, String replyText) {
    final c = calls[index].completer;
    if (!c.isCompleted) {
      c.complete(
        Success<String, DomainFailure>('{"reply":"$replyText"}'),
      );
    }
  }

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) {
    final completer = Completer<Result<String, DomainFailure>>();
    calls.add((prompt: promptPayload, completer: completer));
    return completer.future;
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) {
    final completer = Completer<Result<String, DomainFailure>>();
    calls.add((prompt: promptPayload, completer: completer));
    return completer.future;
  }
}

Future<void> _openGuidanceTab(WidgetTester tester) async {
  final sorTab = find.text('Sor');
  expect(sorTab, findsOneWidget);
  await tester.tap(sorTab);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  testWidgets(
    'Double-tapping an example prompt card submits only once',
    (WidgetTester tester) async {
      final engine = _ControllableInferenceEngine();
      final locator = MobileBootstrap.createLocator(
        endpointsConfig: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.test'),
        ),
        cloudProxyEngineOverride: engine,
        isLocalReadyProvider: () => false,
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();
      await _openGuidanceTab(tester);

      final exampleCard = find.text('Hastalık ve sabır');
      await tester.ensureVisible(exampleCard);
      await tester.pump();

      await tester.tap(exampleCard);
      await tester.tap(exampleCard);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(engine.callCount, 1);
      expect(find.byKey(const Key('guidance_queued_prompt_bar')), findsNothing);
      expect(
        find.text(
          'Hastalığım yüzünden sabrım tükeniyor, kendimi çok yorgun hissediyorum.',
        ),
        findsOneWidget,
      );

      engine.completeAt(0, 'Sabırla bu imtihanı karşılamak mümkündür.');
      await tester.pumpAndSettle();
      expect(
        find.text('Sabırla bu imtihanı karşılamak mümkündür.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Queues a second message while first is pending and auto-sends after first finishes',
    (WidgetTester tester) async {
      final engine = _ControllableInferenceEngine();
      final locator = MobileBootstrap.createLocator(
        endpointsConfig: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.test'),
        ),
        cloudProxyEngineOverride: engine,
        isLocalReadyProvider: () => false,
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();
      await _openGuidanceTab(tester);

      final input = find.byKey(const Key('guidance_narrative_input'));
      final submit = find.byKey(const Key('guidance_submit_button'));

      await tester.enterText(input, 'Sabır nedir?');
      await tester.tap(submit);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(engine.callCount, 1);

      // Submit a second question while first is still running
      await tester.enterText(input, 'Tevekkül nasıl olur?');
      await tester.tap(submit);
      await tester.pump();

      expect(engine.callCount, 1);
      expect(
        find.byKey(const Key('guidance_queued_prompt_bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('guidance_queued_prompt_text')),
        findsOneWidget,
      );
      expect(find.text('Tevekkül nasıl olur?'), findsOneWidget);
      expect(
        find.byKey(const Key('guidance_queue_edit_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('guidance_queue_send_now_button')),
        findsOneWidget,
      );

      // Finish first reply -> queued prompt should auto-send
      engine.completeAt(0, 'İlk cevap geldi.');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(engine.callCount, 2);
      expect(find.byKey(const Key('guidance_queued_prompt_bar')), findsNothing);
      expect(find.text('İlk cevap geldi.'), findsOneWidget);

      engine.completeAt(1, 'İkinci cevap geldi.');
      await tester.pumpAndSettle();
      expect(find.text('İkinci cevap geldi.'), findsOneWidget);
    },
  );

  testWidgets(
    'Editing a queued message moves text back to input and removes queue bar',
    (WidgetTester tester) async {
      final engine = _ControllableInferenceEngine();
      final locator = MobileBootstrap.createLocator(
        endpointsConfig: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.test'),
        ),
        cloudProxyEngineOverride: engine,
        isLocalReadyProvider: () => false,
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();
      await _openGuidanceTab(tester);

      final input = find.byKey(const Key('guidance_narrative_input'));
      final submit = find.byKey(const Key('guidance_submit_button'));

      await tester.enterText(input, 'Birinci soru');
      await tester.tap(submit);
      await tester.pump();

      await tester.enterText(input, 'Düzenlenecek ikinci soru');
      await tester.tap(submit);
      await tester.pump();

      expect(
        find.byKey(const Key('guidance_queued_prompt_bar')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('guidance_queue_edit_button')));
      await tester.pump();

      expect(find.byKey(const Key('guidance_queued_prompt_bar')), findsNothing);
      final field = tester.widget<TextField>(input);
      expect(field.controller?.text, 'Düzenlenecek ikinci soru');

      engine.completeAt(0, 'Birinci yanıt');
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Send-now interrupts pending request and ignores its late completion',
    (WidgetTester tester) async {
      final engine = _ControllableInferenceEngine();
      final locator = MobileBootstrap.createLocator(
        endpointsConfig: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.test'),
        ),
        cloudProxyEngineOverride: engine,
        isLocalReadyProvider: () => false,
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();
      await _openGuidanceTab(tester);

      final input = find.byKey(const Key('guidance_narrative_input'));
      final submit = find.byKey(const Key('guidance_submit_button'));

      await tester.enterText(input, 'Beklenen ilk soru');
      await tester.tap(submit);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.enterText(input, 'Acil ikinci soru');
      await tester.tap(submit);
      await tester.pump();

      await tester.tap(find.byKey(const Key('guidance_queue_send_now_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(engine.callCount, 2);
      expect(find.byKey(const Key('guidance_queued_prompt_bar')), findsNothing);
      expect(
        find.text('Yeni soru gönderildiği için bu yanıt beklenmedi.'),
        findsOneWidget,
      );

      // Late completion of first request must be ignored
      engine.completeAt(0, 'Eski geç gelen yanıt');
      await tester.pump();
      expect(find.text('Eski geç gelen yanıt'), findsNothing);

      // Second request completes cleanly
      engine.completeAt(1, 'Yeni öncelikli yanıt');
      await tester.pumpAndSettle();
      expect(find.text('Yeni öncelikli yanıt'), findsOneWidget);
      expect(find.text('Eski geç gelen yanıt'), findsNothing);
    },
  );

  testWidgets(
    'Queued prompt bar renders cleanly without overflow on 320x568 iPhone SE',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final engine = _ControllableInferenceEngine();
      final locator = MobileBootstrap.createLocator(
        endpointsConfig: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.test'),
        ),
        cloudProxyEngineOverride: engine,
        isLocalReadyProvider: () => false,
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();
      await _openGuidanceTab(tester);

      final input = find.byKey(const Key('guidance_narrative_input'));
      final submit = find.byKey(const Key('guidance_submit_button'));

      await tester.enterText(input, 'İlk uzun soru metni denemesi');
      await tester.tap(submit);
      await tester.pump();

      await tester.enterText(
        input,
        'Çok uzun sıradaki soru metni küçük ekranda taşma yapmamalı',
      );
      await tester.tap(submit);
      await tester.pump();

      expect(
        find.byKey(const Key('guidance_queued_prompt_bar')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      engine.completeAt(0, 'Tamamlandı 1');
      await tester.pump();
      engine.completeAt(1, 'Tamamlandı 2');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
