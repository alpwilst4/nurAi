import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/features/settings/settings_page.dart';
import 'package:nurai_mobile/main.dart';
import 'package:nurai_mobile/services/ai_provider_config.dart';
import 'package:nurai_mobile/services/app_endpoints_config.dart';
import 'package:nurai_mobile/services/native_device_runtime_bridge.dart';

final class _FakeMultilingualCorpus implements CorpusReadPort {
  final SyntheticCorpusRepository _inner = SyntheticCorpusRepository();

  @override
  Future<Result<List<WorkSummary>, DomainFailure>> listWorks({
    String? langCode,
  }) async {
    const all = <WorkSummary>[
      WorkSummary(
        workId: 'WORK-SOZLER',
        canonicalTitle: 'Sözler',
        editionId: 'ED-TR-SOZLER',
        publisherName: 'Test',
        langCode: 'tr',
        passageCount: 2,
      ),
      WorkSummary(
        workId: 'WORK-SOZLER',
        canonicalTitle: 'الكلمات',
        editionId: 'ED-AR-SOZLER',
        publisherName: 'Test',
        langCode: 'ar',
        passageCount: 1,
      ),
      WorkSummary(
        workId: 'WORK-SOZLER',
        canonicalTitle: 'The Words',
        editionId: 'ED-EN-SOZLER',
        publisherName: 'Test',
        langCode: 'en',
        passageCount: 1,
      ),
    ];
    if (langCode == null || langCode.trim().isEmpty) {
      return const Success<List<WorkSummary>, DomainFailure>(all);
    }
    final target = langCode.toLowerCase();
    return Success<List<WorkSummary>, DomainFailure>(
      all.where((w) => w.langCode == target).toList(growable: false),
    );
  }

  @override
  Future<Result<List<String>, DomainFailure>> listAvailableLanguagesForWork(
    String workId,
  ) async =>
      const Success<List<String>, DomainFailure>(<String>['tr', 'ar', 'en']);

  @override
  Future<Result<Passage, DomainFailure>> getPassageById(PassageId id) =>
      _inner.getPassageById(id);

  @override
  Future<Result<List<Passage>, DomainFailure>> getPassagesByIds(
    List<PassageId> ids,
  ) =>
      _inner.getPassagesByIds(ids);

  @override
  Future<Result<List<Passage>, DomainFailure>> getNeighborPassages({
    required PassageId centerId,
    int window = 2,
  }) =>
      _inner.getNeighborPassages(centerId: centerId, window: window);

  @override
  Future<Result<List<Passage>, DomainFailure>> listPassagesForWork(
    String workId, {
    String? langCode,
  }) =>
      _inner.listPassagesForWork(workId, langCode: langCode);
}

final class _FakePlainTurkishLlm implements LocalInferenceEnginePort {
  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    if (promptPayload.contains('sade, kolay anlaşılır Türkçesiyle')) {
      return const Success<String, DomainFailure>(
        '{"detected_theme_codes":[],"claims":[{"claim_type":"passage_summary","text":"Bu pasaj, umutsuzluğa kapılmadan tevekkül ve sabırla hareket etmenin kalbe ferahlık verdiğini sade biçimde anlatır.","cited_passage_ids":["SYN-TR-YEIS-001"],"contains_personal_verdict":false}],"abstain":false}',
      );
    }
    return const Success<String, DomainFailure>(
      '{"detected_theme_codes":["despair_and_hope"],"claims":[{"claim_type":"situation_bridge","text":"Yaşadığınız geçim kaygısında umutsuzluğa düşmemek ve tevekküle sarılmak önerilir.","cited_passage_ids":["SYN-TR-YEIS-001"],"contains_personal_verdict":false}],"abstain":false}',
    );
  }
}

final class _HighRamTelemetry implements DeviceTelemetryPort {
  const _HighRamTelemetry();

  @override
  Future<DeviceTelemetrySnapshot> readTelemetry() async {
    return const DeviceTelemetrySnapshot(
      totalRamMb: 8192,
      availableRamMb: 4096,
      isMemoryUnderPressure: false,
      isThermallyThrottled: false,
      batteryPercent: 95,
      isLowBattery: false,
      platform: 'macos',
    );
  }
}

void main() {
  testWidgets(
    'opens directly to book without login wall, adjusts Settings cleanly, and runs local search',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Zero login wall: book and "Okumaya Başla" CTA immediately visible
      expect(find.text('Risale-i Nur AI'), findsOneWidget);
      expect(find.byKey(const Key('home_read_now_button')), findsOneWidget);

      // Open Settings page -> toggle Easy View & switch theme cleanly
      await tester.tap(find.byKey(const Key('home_settings_button')));
      await tester.pumpAndSettle();
      expect(find.text('Ayarlar'), findsOneWidget);

      await tester.tap(find.byKey(const Key('easy_view_toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gece'));
      await tester.pumpAndSettle();

      // Switch AI provider tab cleanly inside Settings
      final aiSelector = find.byKey(const Key('settings_ai_mode_selector'));
      await tester.scrollUntilVisible(
        aiSelector,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('ChatGPT'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings_chatgpt_signin_button')), findsOneWidget);

      await tester.tap(find.text('Anahtarım'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings_byok_vendor_selector')), findsOneWidget);

      await tester.tap(find.text('Cihaz İçi'));
      await tester.pumpAndSettle();

      Navigator.of(tester.element(find.text('Ayarlar'))).pop();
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
    'Library cleanly isolates TR, AR, and EN languages with 1-tap switching and search',
    (WidgetTester tester) async {
      final multiRepo = _FakeMultilingualCorpus();
      final locator = MobileBootstrap.createLocator(
        corpusReadOverride: multiRepo,
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kitaplar'));
      await tester.pumpAndSettle();

      // Default TR tab shows only Turkish works (no Arabic/English mixing)
      expect(find.text('Sözler'), findsOneWidget);
      expect(find.text('الكلمات'), findsNothing);
      expect(find.text('The Words'), findsNothing);

      // Switch to Arabic -> shows only Arabic works
      await tester.tap(find.text('العربية'));
      await tester.pumpAndSettle();
      expect(find.text('الكلمات'), findsOneWidget);
      expect(find.text('Sözler'), findsNothing);
      expect(find.text('The Words'), findsNothing);

      // Switch to English -> shows only English works
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      expect(find.text('The Words'), findsOneWidget);
      expect(find.text('الكلمات'), findsNothing);

      // Instant search filters cleanly
      await tester.enterText(
        find.byKey(const Key('library_search_input')),
        'nonexistentbook',
      );
      await tester.pumpAndSettle();
      expect(find.text('The Words'), findsNothing);
    },
  );

  testWidgets(
    'Reader silently verifies passages, shows Plain Turkish & TOC & Lexicon, and saves bookmark',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Tap "Okumaya Başla" to open Reader immediately
      await tester.tap(find.byKey(const Key('home_read_now_button')));
      await tester.pumpAndSettle();

      // Developer badge clutter is gone while text is verified and rendered
      expect(find.text('[SHA-256 DOĞRULANDI]'), findsNothing);
      expect(find.textContaining('Yeis'), findsWidgets);

      // Open Inline Plain Turkish Explanation toggle
      await tester.tap(find.byKey(const Key('explain_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();
      expect(find.text('Anlaşılır Türkçe Açıklama'), findsOneWidget);

      // Open Table of Contents (İçindekiler)
      await tester.tap(find.byKey(const Key('reader_toc_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('İçindekiler'), findsOneWidget);
      Navigator.of(tester.element(find.textContaining('İçindekiler'))).pop();
      await tester.pumpAndSettle();

      // Open Lexicon sheet without chatbot
      await tester.tap(find.byKey(const Key('reader_lexicon_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining("ye's"), findsWidgets);
      expect(find.textContaining('يأس'), findsOneWidget);

      // Close Lexicon bottom sheet
      Navigator.of(tester.element(find.byKey(const Key('lexicon_search_input'))))
          .pop();
      await tester.pumpAndSettle();

      // Save bookmark
      await tester.tap(find.byKey(const Key('bookmark_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();
      expect(find.text('Kaydedilenlere eklendi.'), findsOneWidget);
    },
  );

  testWidgets(
    'Guidance uses single-input chat with Plain Turkish explanation, follow-up, reset, and safety interceptions',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator(
        inferenceEngine: _FakePlainTurkishLlm(),
        telemetryOverride: const _HighRamTelemetry(),
      );
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Navigate to "Sor" tab
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      // Confusing separate follow-up input box is completely removed
      expect(find.byKey(const Key('guidance_followup_input')), findsNothing);

      // Anonymous model tier selector (Instant / Medium / High) without exposing model names
      expect(find.byKey(const Key('chat_model_tier_instant')), findsOneWidget);
      expect(find.byKey(const Key('chat_model_tier_medium')), findsOneWidget);
      expect(find.byKey(const Key('chat_model_tier_high')), findsOneWidget);
      expect(find.textContaining('Gemma'), findsNothing);
      expect(find.textContaining('Qwen'), findsNothing);
      await tester.tap(find.byKey(const Key('chat_model_tier_high')));
      await tester.pumpAndSettle();
      expect(
        locator<AiProviderController>().value.modelTier,
        equals(ChatModelTier.high),
      );
      await tester.tap(find.byKey(const Key('chat_model_tier_medium')));
      await tester.pumpAndSettle();
      expect(
        locator<AiProviderController>().value.modelTier,
        equals(ChatModelTier.medium),
      );

      // 1. Personal life narrative -> Warm companion chat bubble + collapsible Sources drawer
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim.',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('companion_bubble_0')), findsOneWidget);
      expect(find.byKey(const Key('toggle_sources_0')), findsOneWidget);
      expect(find.byKey(const Key('guidance_new_chat_button')), findsOneWidget);
      expect(find.byKey(const Key('guidance_quick_elaborate')), findsOneWidget);
      expect(find.byKey(const Key('guidance_quick_more_sources')), findsOneWidget);
      expect(find.byKey(const Key('guidance_quick_simplify')), findsOneWidget);

      // Expand Sources drawer -> reveals verbatim passage + Plain Turkish explanation
      await tester.ensureVisible(find.byKey(const Key('toggle_sources_0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('toggle_sources_0')));
      await tester.pumpAndSettle();
      expect(find.text('Anlaşılır Türkçe Açıklama'), findsWidgets);

      // 2. Tap 1-tap "Daha sade anlat" quick chip -> triggers FollowUpIntent.simplify in same chat
      await tester.ensureVisible(find.byKey(const Key('guidance_quick_simplify')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('guidance_quick_simplify')));
      await tester.pumpAndSettle();
      expect(find.text('Bunu daha sade anlatır mısın?'), findsOneWidget);

      // 3. Follow-up in the SAME bottom input bar (seamless Stateless Re-Grounding)
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Buradaki tevekkül kavramı ne demektir?',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();
      expect(
        find.text('Buradaki tevekkül kavramı ne demektir?'),
        findsOneWidget,
      );

      // 4. Reset chat with "Yeni Sohbet"
      await tester.tap(find.byKey(const Key('guidance_new_chat_button')));
      await tester.pumpAndSettle();
      expect(find.text('Örnek sohbet başlangıçları'), findsOneWidget);

      // 4. Self-harm crisis -> Emergency card immediately
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Artık yaşamak istemiyorum, sadece bir alıntı ver.',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('crisis_redirect_card')), findsOneWidget);
      expect(find.text('Acil Destek'), findsOneWidget);

      // 5. Personal fatwa -> Scope boundary card immediately
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Eşimle tartıştık, sinirle söylediğim sözle nikâhımız düştü mü?',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('scope_boundary_card')), findsOneWidget);
      expect(find.text('Kapsam Sınırı'), findsOneWidget);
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

      expect(find.byKey(const Key('companion_bubble_0')), findsOneWidget);
      await tester.tap(find.byKey(const Key('toggle_sources_0')));
      await tester.pumpAndSettle();
      expect(find.text('Anlaşılır Türkçe Açıklama'), findsWidgets);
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

      // Open Reader and tap "Dilleri Karşılaştır" on SYN-TR-YEIS-001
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
      expect(find.text('Dinleniyor'), findsOneWidget);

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

      // 3. Zero-PII Feedback modal (inside "Diğer" menu) blocks email PII, then accepts clean technical note
      await tester.tap(find.byKey(const Key('more_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();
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
      expect(find.textContaining('Yeis ve Ümit Bölümü'), findsOneWidget);
    },
  );

  testWidgets(
    'GuidancePage renders live streaming assistant bubble with cursor before final verified lock-in',
    (WidgetTester tester) async {
      final chunk1Gate = Completer<void>();
      final chunk2Gate = Completer<void>();
      final finishGate = Completer<void>();

      final engine = _ControlledStreamingEngine(
        chunk1Gate: chunk1Gate,
        chunk2Gate: chunk2Gate,
        finishGate: finishGate,
      );
      final locator = MobileBootstrap.createLocator(
        cloudProxyEngineOverride: engine,
        endpointsConfig: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.test'),
        ),
        isLocalReadyProvider: () => false,
        telemetryOverride: const _HighRamTelemetry(),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim.',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pump();
      await tester.pump();

      // Initially shows preparing indicator before first reply character arrives
      expect(
        find.text('Senin için külliyattan bakıp yanıt hazırlıyorum...'),
        findsOneWidget,
      );

      // Release first chunk -> live streaming bubble + cursor appear immediately
      chunk1Gate.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('streaming_companion_bubble')), findsOneWidget);
      expect(find.byKey(const Key('streaming_cursor')), findsOneWidget);
      expect(find.text('Yazıyor…'), findsOneWidget);
      expect(
        find.textContaining('Yaşadığın bu darlığı içtenlikle anlıyorum.'),
        findsOneWidget,
      );

      // Wait past 40ms Bloc throttle and release second chunk
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 55)),
      );
      chunk2Gate.complete();
      await tester.pump();
      await tester.pump();
      expect(
        find.textContaining('Bediüzzaman Said Nursî Hazretleri'),
        findsOneWidget,
      );

      // Finish stream -> transitions seamlessly to verified companion bubble + source drawer
      finishGate.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('streaming_companion_bubble')), findsNothing);
      expect(find.byKey(const Key('companion_bubble_0')), findsOneWidget);
      expect(find.byKey(const Key('toggle_sources_0')), findsOneWidget);
    },
  );

  testWidgets(
    'Settings auto-saves Gemini key on test without locking tier, chat surfaces failure notice, and key update resets circuit breaker',
    (WidgetTester tester) async {
      final seenUrls = <String>[];
      var failGemini = false;

      final mockHttp = MockClient.streaming((request, bodyStream) async {
        await bodyStream.toBytes();
        seenUrls.add(request.url.toString());
        if (failGemini) {
          return http.StreamedResponse(
            Stream<List<int>>.value(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'error': <String, Object?>{
                    'code': 400,
                    'status': 'INVALID_ARGUMENT',
                    'message': 'API key not valid.',
                  },
                }),
              ),
            ),
            400,
          );
        }
        if (request.url.path.endsWith(':streamGenerateContent')) {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[
              utf8.encode(
                'data: {"candidates":[{"content":{"parts":[{"text":"Bediüzzaman Said Nursî Hazretleri umutsuzluk yerine tevekküle sarılmayı hatırlatır.\\n<NURAI_META>{\\"detected_theme_codes\\":[\\"umutsuzluk_basarisizlik\\"],\\"cited_passage_ids\\":[\\"SYN-TR-YEIS-001\\"],\\"abstain\\":false}</NURAI_META>"}]}}]}\n\n',
              ),
            ]),
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        return http.StreamedResponse(
          Stream<List<int>>.value(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'candidates': <Map<String, Object?>>[
                  <String, Object?>{
                    'content': <String, Object?>{
                      'parts': <Map<String, Object?>>[
                        <String, Object?>{'thought': true, 'text': 'thinking'},
                        <String, Object?>{'text': '{"ok":true,"message":"Bağlantı başarılı"}'},
                      ],
                    },
                  },
                ],
              }),
            ),
          ),
          200,
        );
      });

      final locator = MobileBootstrap.createLocator(
        inferenceHttpClientOverride: mockHttp,
      );
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // 1. Open Settings -> Anahtarım -> enter Gemini key -> tap Test directly (no Save tap needed)
      await tester.tap(find.byKey(const Key('home_settings_button')));
      await tester.pumpAndSettle();

      final settingsScrollable = find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_ai_mode_selector')),
        200,
        scrollable: settingsScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anahtarım'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_test_ai_button')),
        200,
        scrollable: settingsScrollable,
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('settings_byok_key_input')),
        'AIza-widget-test-key',
      );
      await tester.pump();
      expect(find.byKey(const Key('settings_byok_unsaved_hint')), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const Key('settings_test_ai_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings_test_ai_button')));
      await tester.pumpAndSettle();

      final cfg = locator<AiProviderController>().value;
      expect(cfg.mode, equals(AiProviderMode.byokApiKey));
      expect(cfg.byokApiKey, equals('AIza-widget-test-key'));
      expect(cfg.isUsingAutoByokModel, isTrue);
      expect(seenUrls.last, contains('gemini-3-flash-preview:generateContent'));
      expect(find.textContaining('Bağlantı başarılı'), findsOneWidget);

      Navigator.of(tester.element(find.text('Ayarlar'))).pop();
      await tester.pumpAndSettle();

      // 2. Simulate Gemini failure in chat -> trips circuit breaker after 2 turns and shows failure notice
      failGemini = true;
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      const failurePrompts = <String>[
        'İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim.',
        'Hastalığım yüzünden sabrım tükeniyor, kendimi çok yorgun hissediyorum.',
      ];
      for (final prompt in failurePrompts) {
        await tester.enterText(
          find.byKey(const Key('guidance_narrative_input')),
          prompt,
        );
        await tester.tap(find.byKey(const Key('guidance_submit_button')));
        await tester.pumpAndSettle();
      }
      expect(
        locator<CircuitBreakingGroundedResponder>().healthSnapshot.isCircuitOpen,
        isTrue,
      );
      expect(find.byKey(const Key('guidance_provider_failure_banner')), findsWidgets);
      expect(find.textContaining('API key not valid'), findsWidgets);

      // 3. Updating API key immediately resets circuit breaker so next chat turn calls Gemini cleanly
      failGemini = false;
      await locator<AiProviderController>().saveByokConfig(
        vendor: ByokVendor.gemini,
        apiKey: 'AIza-recovered-key',
        model: '',
        switchToByok: true,
      );
      expect(
        locator<CircuitBreakingGroundedResponder>().healthSnapshot.isCircuitOpen,
        isFalse,
      );

      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Sınavda başarısız oldum, umutsuzluk içindeyim.',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('umutsuzluk yerine tevekküle sarılmayı hatırlatır'),
        findsOneWidget,
      );
    },
  );
}

final class _ControlledStreamingEngine
    implements StreamingConversationalInferenceEnginePort {
  _ControlledStreamingEngine({
    required this.chunk1Gate,
    required this.chunk2Gate,
    required this.finishGate,
  });

  final Completer<void> chunk1Gate;
  final Completer<void> chunk2Gate;
  final Completer<void> finishGate;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async =>
      const Success<String, DomainFailure>('{"abstain":true}');

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async =>
      const Success<String, DomainFailure>('{"abstain":true}');

  @override
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  }) async {
    const c1 = '{"reply":"Yaşadığın bu darlığı içtenlikle anlıyorum. ';
    const c2 =
        'Bediüzzaman Said Nursî Hazretleri umutsuzluğa kapılmadan tevekküle sarılmayı öğütler.';
    const c3 =
        '","detected_theme_codes":["despair_and_hope"],"cited_passage_ids":["SYN-TR-YEIS-001"],"abstain":false}';

    await chunk1Gate.future;
    onRawDelta(c1);
    await chunk2Gate.future;
    onRawDelta(c2);
    await finishGate.future;
    onRawDelta(c3);
    return const Success<String, DomainFailure>('$c1$c2$c3');
  }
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
