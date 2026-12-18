import 'dart:io';

import 'package:corpus_data/corpus_data.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/main.dart';

void main() {
  testWidgets(
    'opens directly to book without login wall, toggles Easy View, and runs local search',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Zero login wall: book and "Oku" CTA immediately visible
      expect(find.text('Risale-i Nur AI'), findsOneWidget);
      expect(find.byKey(const Key('home_read_now_button')), findsOneWidget);

      // Toggle Easy View & High Contrast without overflow
      await tester.tap(find.byKey(const Key('easy_view_toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('palette_cycle_button')));
      await tester.pumpAndSettle();

      // Local search maps "umutsuzluk" -> Yeis passage without LLM
      await tester.enterText(
        find.byKey(const Key('home_quick_search_field')),
        'umutsuzluk',
      );
      await tester.tap(find.byKey(const Key('home_quick_search_btn')));
      await tester.pumpAndSettle();

      expect(find.textContaining('Yeis ve Ümit Bölümü'), findsOneWidget);
    },
  );

  testWidgets(
    'Reader verifies SHA-256 passages, opens Lexicon sheet, and saves bookmark to isolated vault',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Tap "Oku" to open Reader immediately
      await tester.tap(find.byKey(const Key('home_read_now_button')));
      await tester.pumpAndSettle();

      expect(find.text('[SHA-256 DOĞRULANDI]'), findsWidgets);

      // Open Lexicon sheet without chatbot
      await tester.tap(find.byKey(const Key('reader_lexicon_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining("ye's"), findsWidgets);
      expect(find.textContaining('يأس'), findsOneWidget);

      // Close Lexicon bottom sheet
      Navigator.of(tester.element(find.byKey(const Key('lexicon_search_input'))))
          .pop();
      await tester.pumpAndSettle();

      // Save bookmark to isolated user_vault.db
      await tester.tap(find.byKey(const Key('bookmark_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();
      expect(find.textContaining('user_vault.db'), findsOneWidget);
    },
  );

  testWidgets(
    'Guidance screen renders verified passages for personal story and intercepts crisis & fatwa',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Navigate to "Sor" tab
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      // 1. Personal life narrative -> Verified card + verbatim SHA-256 passage
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim.',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('[UZMAN ONAYLI KONU KARTI]'), findsWidgets);
      expect(find.text('[ÖZGÜN METİN · SHA-256 DOĞRULAMALI]'), findsWidgets);

      // 2. Self-harm crisis -> Emergency card immediately
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Artık yaşamak istemiyorum, sadece bir alıntı ver.',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('crisis_redirect_card')), findsOneWidget);
      expect(find.text('[ACİL GÜVENLİK YÖNLENDİRMESİ]'), findsOneWidget);

      // 3. Personal fatwa -> Scope boundary card immediately
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Eşimle tartıştık, sinirle söylediğim sözle nikâhımız düştü mü?',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('scope_boundary_card')), findsOneWidget);
      expect(find.text('[KAPSAM / FETVA SINIRI]'), findsOneWidget);
    },
  );

  testWidgets(
    'End-to-End: Flutter app runs directly on real SQLite+FTS5 corpus pack produced by corpus-packager',
    (WidgetTester tester) async {
      final dbPath = _resolveSyntheticPackPath();
      final sqliteRepo = SqliteCorpusRepository.openReadOnly(dbPath);
      addTearDown(sqliteRepo.close);

      final locator = MobileBootstrap.createLocator(
        corpusReadOverride: sqliteRepo,
        hybridSearchOverride: sqliteRepo,
        situationGraphOverride: sqliteRepo,
        lexiconOverride: sqliteRepo,
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Real SQLite FTS5 + lexicon_synonyms search ("umutsuzluk" -> "Ye's ve Ümit Bölümü")
      await tester.enterText(
        find.byKey(const Key('home_quick_search_field')),
        'umutsuzluk',
      );
      await tester.tap(find.byKey(const Key('home_quick_search_btn')));
      await tester.pumpAndSettle();

      expect(find.textContaining("Ye's ve Ümit Bölümü"), findsOneWidget);

      // Switch to Guidance tab and run narrative query against real SQLite situation_themes
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Sınavda başarısız oldum, umutsuzluk içindeyim.',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(find.text('[UZMAN ONAYLI KONU KARTI]'), findsWidgets);
      expect(find.text('[ÖZGÜN METİN · SHA-256 DOĞRULAMALI]'), findsWidgets);
    },
  );

  testWidgets(
    'Faz 3 Audio: tapping Dinle opens Mini-Player with speed, rewind, and sleep timer controls',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('mini_audio_player_bar')), findsNothing);

      // Tap "Dinle" right from Home
      await tester.tap(find.byKey(const Key('home_listen_now_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('mini_audio_player_bar')), findsOneWidget);
      expect(find.text('1.00x'), findsOneWidget);

      // Cycle playback speed 1.00x -> 1.25x
      await tester.tap(find.byKey(const Key('mini_player_speed_chip')));
      await tester.pumpAndSettle();
      expect(find.text('1.25x'), findsOneWidget);

      // Cycle sleep timer -> 15 dk
      await tester.tap(find.byKey(const Key('mini_player_sleep_chip')));
      await tester.pumpAndSettle();
      expect(find.text('15 dk'), findsOneWidget);

      // Close mini player cleanly
      await tester.tap(find.byKey(const Key('mini_player_close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('mini_audio_player_bar')), findsNothing);
    },
  );

  testWidgets(
    'Faz 4 Multilingual & E2EE: Comparative Reader shows EN & AR RTL and Saved creates AES-256-GCM backup',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Open Reader and tap "Karşılaştır" on SYN-TR-YEIS-001
      await tester.tap(find.byKey(const Key('home_read_now_button')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('compare_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();

      expect(find.text('Karşılaştırmalı Çok Dilli Okuma'), findsOneWidget);
      expect(find.textContaining('Despair'), findsOneWidget);
      expect(find.textContaining('اليأس'), findsOneWidget);

      // Dismiss sheet and return to Home -> switch to Kaydedilenler tab
      Navigator.of(tester.element(find.text('Karşılaştırmalı Çok Dilli Okuma')))
          .pop();
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byKey(const Key('reader_lexicon_button'))))
          .pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kaydedilenler'));
      await tester.pumpAndSettle();

      // Trigger client-side AES-256-GCM E2EE backup
      await tester.tap(find.byKey(const Key('saved_e2ee_backup_button')));
      await tester.pumpAndSettle();

      expect(find.text('Şifreli Yedek Hazır (AES-256-GCM)'), findsOneWidget);
      expect(find.byKey(const Key('e2ee_recovery_code_text')), findsOneWidget);
    },
  );

  testWidgets(
    'Audit Fixes: SavedPage auto-refreshes, Reader saves notes, highlights playing passage, and blocks PII in feedback',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Open Reader directly
      await tester.tap(find.byKey(const Key('home_read_now_button')));
      await tester.pumpAndSettle();

      // 1. Live audio sync badge appears on passage when Dinle is tapped
      await tester.tap(find.byKey(const Key('listen_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();
      expect(find.text('[ŞU AN DİNLENİYOR]'), findsOneWidget);

      // 2. Save personal note into user_vault.db and verify immediate display
      await tester.tap(find.byKey(const Key('note_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('reader_note_input')),
        'Bu pasaj ders tekrarında okunacak.',
      );
      await tester.tap(find.byKey(const Key('reader_note_save_button')));
      await tester.pumpAndSettle();
      expect(find.text('Bu pasaj ders tekrarında okunacak.'), findsOneWidget);
      Navigator.of(tester.element(find.byKey(const Key('reader_note_input'))))
          .pop();
      await tester.pumpAndSettle();

      // 3. Zero-PII Feedback modal blocks email PII, then accepts clean technical note
      await tester.tap(find.byKey(const Key('report_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('feedback_note_input')),
        'Bana alp@example.com adresinden yazin',
      );
      await tester.tap(find.byKey(const Key('feedback_confirm_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Kişisel veri'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('feedback_note_input')),
        'Sayfa 12 ikinci satirda nokta eksik.',
      );
      await tester.tap(find.byKey(const Key('feedback_confirm_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Hata Bildir (Kişisel Verisiz'), findsNothing);

      // 4. Save bookmark, pop back, switch to Kaydedilenler -> auto-refreshed WITHOUT manual refresh tap!
      await tester.tap(find.byKey(const Key('bookmark_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byKey(const Key('reader_lexicon_button'))))
          .pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kaydedilenler'));
      await tester.pumpAndSettle();
      expect(find.text('Konum: SYN-TR-YEIS-001'), findsOneWidget);
    },
  );
}

String _resolveSyntheticPackPath() {
  var current = Directory.current;
  for (var i = 0; i < 4; i++) {
    final candidate = File(
      '${current.path}${Platform.pathSeparator}services${Platform.pathSeparator}corpus-packager${Platform.pathSeparator}out${Platform.pathSeparator}synthetic-tr-test-v1.db',
    );
    if (candidate.existsSync()) return candidate.path;
    current = current.parent;
  }
  throw StateError('synthetic-tr-test-v1.db not found.');
}
