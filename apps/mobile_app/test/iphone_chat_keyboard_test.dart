import 'dart:io';

import 'package:audio_data/audio_data.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/main.dart';

void main() {
  testWidgets(
    'iPhone 13 (390x844) chat stays unfocused on entry, submits via iOS Send key & button, renders reply, and dismisses keyboard',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // 1. Focus home search field, then switch to Sor tab:
      // keyboard/focus must clear and Sor input must NOT auto-focus.
      await tester.tap(find.byKey(const Key('home_quick_search_field')));
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.hasFocus, isTrue);

      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      final inputFinder = find.byKey(const Key('guidance_narrative_input'));
      expect(inputFinder, findsOneWidget);
      final inputWidget = tester.widget<TextField>(inputFinder);
      expect(inputWidget.autofocus, isFalse);
      expect(inputWidget.keyboardType, TextInputType.text);
      expect(inputWidget.textInputAction, TextInputAction.send);
      expect(inputWidget.focusNode?.hasFocus, isFalse);

      // 2. Keyboard opens ONLY when tapping the text box, and dismisses on tap outside.
      await tester.tap(inputFinder);
      await tester.pump();
      expect(inputWidget.focusNode?.hasFocus, isTrue);

      await tester.tap(find.text('Risale-i Nur Sohbeti'));
      await tester.pump();
      expect(inputWidget.focusNode?.hasFocus, isFalse);

      // 3. Typing and pressing iOS keyboard Send key submits, shows reply, and dismisses keyboard.
      await tester.tap(inputFinder);
      await tester.pump();
      expect(inputWidget.focusNode?.hasFocus, isTrue);

      await tester.enterText(inputFinder, 'İşimi kaybettim, çok ümitsizim.');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();

      expect(inputWidget.focusNode?.hasFocus, isFalse);
      expect(find.text('İşimi kaybettim, çok ümitsizim.'), findsOneWidget);
      expect(find.byKey(const Key('companion_bubble_0')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 4. Tapping Send button while input is focused must submit (not get cancelled by TapRegion onTapOutside)
      // and dismiss keyboard cleanly.
      await tester.tap(inputFinder);
      await tester.pump();
      expect(inputWidget.focusNode?.hasFocus, isTrue);

      await tester.enterText(inputFinder, 'Tevekkül nedir?');
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(inputWidget.focusNode?.hasFocus, isFalse);
      expect(find.text('Tevekkül nedir?'), findsOneWidget);
      expect(find.byKey(const Key('companion_bubble_1')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'iPhone 13 (390x844) with real bundled starter_corpus_pack.db renders visible response for unmatched prompts',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      final tmpDir = Directory.systemTemp.createTempSync('nurai_ios_starter_');
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final starterDb = File('assets/packs/starter_corpus_pack.db');
      expect(starterDb.existsSync(), isTrue);

      final locator = await tester.runAsync(
        () => MobileBootstrap.openDeviceFiles(
          corpusSqlitePath: starterDb.path,
          vaultSqlitePath: '${tmpDir.path}${Platform.pathSeparator}vault.db',
          audioDriverOverride: SimulatedPlatformAudioDriver(),
        ),
      );
      await tester.pumpWidget(RisaleNurAiApp(locator: locator!));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      final inputFinder = find.byKey(const Key('guidance_narrative_input'));
      final inputWidget = tester.widget<TextField>(inputFinder);
      expect(inputWidget.focusNode?.hasFocus, isFalse);

      await tester.tap(inputFinder);
      await tester.pump();
      await tester.enterText(inputFinder, 'Merhaba bugün nasılsın?');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();

      expect(inputWidget.focusNode?.hasFocus, isFalse);
      expect(find.text('Merhaba bugün nasılsın?'), findsOneWidget);
      // Either a grounded bubble or an explicit abstention card is shown — never blank.
      final hasAnswerCard =
          find.byKey(const Key('companion_bubble_0')).evaluate().isNotEmpty ||
              find.text('Doğrudan Kaynak Bulunamadı').evaluate().isNotEmpty;
      expect(hasAnswerCard, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
