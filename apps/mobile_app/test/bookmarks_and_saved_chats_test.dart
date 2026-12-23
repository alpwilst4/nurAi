import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/features/saved/saved_vault_backup_codec.dart';
import 'package:nurai_mobile/main.dart';
import 'package:nurai_mobile/services/native_device_runtime_bridge.dart';
import 'package:nurai_mobile/theme/app_theme.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

final class _FakeGuidanceLlm implements LocalInferenceEnginePort {
  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    return const Success<String, DomainFailure>(
      '{"detected_theme_codes":["despair_and_hope"],"claims":[{"claim_type":"situation_bridge","text":"Yaşadığın zorlukta umutsuzluğa kapılmadan tevekkül ve sabırla adım atmak kalbe genişlik verir.","cited_passage_ids":["SYN-TR-YEIS-001"],"contains_personal_verdict":false}],"abstain":false}',
    );
  }
}

final class _StaticTelemetry implements DeviceTelemetryPort {
  const _StaticTelemetry();

  @override
  Future<DeviceTelemetrySnapshot> readTelemetry() async {
    return const DeviceTelemetrySnapshot(
      totalRamMb: 8192,
      availableRamMb: 4096,
      isMemoryUnderPressure: false,
      isThermallyThrottled: false,
      batteryPercent: 90,
      isLowBattery: false,
      platform: 'ios',
    );
  }
}

Icon _bookmarkIconOf(WidgetTester tester, Key buttonKey) {
  final iconFinder = find.descendant(
    of: find.byKey(buttonKey),
    matching: find.byType(Icon),
  );
  return tester.widget<Icon>(iconFinder.first);
}

void main() {
  testWidgets(
    'Reader passage bookmark toggles solid dark fill vs outline and syncs with SavedPage',
    (tester) async {
      final vault = SqlitePersonalVaultRepository.inMemory();
      addTearDown(vault.close);
      final locator = MobileBootstrap.createLocator(
        personalVaultOverride: vault,
        chatHistoryOverride: vault,
        telemetryOverride: const _StaticTelemetry(),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('home_read_now_button')));
      await tester.pumpAndSettle();

      const bmKey = Key('bookmark_SYN-TR-YEIS-001');
      final lightTheme = AppThemeBuilder.build(const ReadingSettings());

      // Initially hollow outline
      var icon = _bookmarkIconOf(tester, bmKey);
      expect(icon.icon, Icons.bookmark_border_rounded);
      expect(icon.color, lightTheme.colorScheme.onSurfaceVariant);

      // Tap -> solid dark filled icon
      await tester.tap(find.byKey(bmKey));
      await tester.pumpAndSettle();
      icon = _bookmarkIconOf(tester, bmKey);
      expect(icon.icon, Icons.bookmark_rounded);
      expect(icon.color, lightTheme.colorScheme.onSurface);
      expect(find.text('Kaydedilenlere eklendi.'), findsOneWidget);

      // Tap again -> removes bookmark and reverts to outline
      await tester.tap(find.byKey(bmKey));
      await tester.pumpAndSettle();
      icon = _bookmarkIconOf(tester, bmKey);
      expect(icon.icon, Icons.bookmark_border_rounded);
      expect(find.text('Kaydedilenlerden kaldırıldı.'), findsOneWidget);

      // Save again, delete from SavedPage, return to Reader -> icon is outline again
      await tester.tap(find.byKey(bmKey));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, bmKey).icon, Icons.bookmark_rounded);

      Navigator.of(tester.element(find.byKey(const Key('reader_toc_button'))))
          .pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kaydedilenler'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('saved_passage_item_SYN-TR-YEIS-001')), findsOneWidget);

      await tester.tap(find.byTooltip('Kaldır').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('saved_passage_item_SYN-TR-YEIS-001')), findsNothing);

      await tester.tap(find.text('Ana Sayfa'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home_read_now_button')));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, bmKey).icon, Icons.bookmark_border_rounded);
    },
  );

  testWidgets(
    'Night theme renders saved bookmark icon with high-contrast light fill',
    (tester) async {
      final vault = SqlitePersonalVaultRepository.inMemory();
      addTearDown(vault.close);
      final locator = MobileBootstrap.createLocator(
        personalVaultOverride: vault,
        chatHistoryOverride: vault,
        telemetryOverride: const _StaticTelemetry(),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Switch to Night theme via Settings
      await tester.tap(find.byKey(const Key('home_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gece'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.text('Ayarlar'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('home_read_now_button')));
      await tester.pumpAndSettle();

      const bmKey = Key('bookmark_SYN-TR-YEIS-001');
      await tester.tap(find.byKey(bmKey));
      await tester.pumpAndSettle();

      final icon = _bookmarkIconOf(tester, bmKey);
      expect(icon.icon, Icons.bookmark_rounded);
      expect(icon.color, const Color(0xFFF0ECE3));
    },
  );

  testWidgets(
    'Whole-book bookmark syncs between LibraryPage, ReaderPage AppBar, and SavedPage',
    (tester) async {
      final vault = SqlitePersonalVaultRepository.inMemory();
      addTearDown(vault.close);
      final corpus = SyntheticCorpusRepository();
      final works = ((await corpus.listWorks(langCode: 'tr'))
              as Success<List<WorkSummary>, DomainFailure>)
          .value;
      final firstWork = works.first;

      final locator = MobileBootstrap.createLocator(
        corpusReadOverride: corpus,
        hybridSearchOverride: corpus,
        situationGraphOverride: corpus,
        lexiconOverride: corpus,
        alignmentOverride: corpus,
        personalVaultOverride: vault,
        chatHistoryOverride: vault,
        telemetryOverride: const _StaticTelemetry(),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kitaplar'));
      await tester.pumpAndSettle();

      final libBookBmKey = Key('bookmark_book_${firstWork.workId}_${firstWork.langCode}');
      expect(_bookmarkIconOf(tester, libBookBmKey).icon, Icons.bookmark_border_rounded);

      await tester.tap(find.byKey(libBookBmKey));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, libBookBmKey).icon, Icons.bookmark_rounded);

      // Open Reader via book card -> AppBar bookmark button is already filled
      await tester.tap(find.byKey(Key('book_card_${firstWork.workId}_${firstWork.langCode}')));
      await tester.pumpAndSettle();
      const readerBookBmKey = Key('reader_bookmark_book_button');
      expect(_bookmarkIconOf(tester, readerBookBmKey).icon, Icons.bookmark_rounded);

      // Verify appears in SavedPage under Kitaplar filter
      Navigator.of(tester.element(find.byKey(const Key('reader_toc_button'))))
          .pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kaydedilenler'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('saved_filter_books')));
      await tester.pumpAndSettle();
      final savedBookKey = Key('saved_book_item_${firstWork.workId}_${firstWork.langCode}');
      expect(find.byKey(savedBookKey), findsOneWidget);

      // Tap saved book -> opens ReaderPage, unsave from AppBar
      await tester.tap(find.byKey(savedBookKey));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, readerBookBmKey).icon, Icons.bookmark_rounded);
      await tester.tap(find.byKey(readerBookBmKey));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, readerBookBmKey).icon, Icons.bookmark_border_rounded);

      Navigator.of(tester.element(find.byKey(const Key('reader_toc_button'))))
          .pop();
      await tester.pumpAndSettle();

      // Switch back to LibraryPage -> icon is outline again
      await tester.tap(find.text('Kitaplar'));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, libBookBmKey).icon, Icons.bookmark_border_rounded);
    },
  );

  testWidgets(
    'AI chat session, individual AI reply, and cited passage bookmarking work end-to-end with filtering, search, detail sheet, and deletion lifecycle',
    (tester) async {
      final vault = SqlitePersonalVaultRepository.inMemory();
      addTearDown(vault.close);
      final locator = MobileBootstrap.createLocator(
        inferenceEngine: _FakeGuidanceLlm(),
        personalVaultOverride: vault,
        chatHistoryOverride: vault,
        telemetryOverride: const _StaticTelemetry(),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Ask a question in Guidance ("Sor")
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Geçim sıkıntısı ve umutsuzluk içindeyim.',
      );
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      // Save individual AI reply bubble
      const turnBmKey = Key('guidance_bookmark_turn_0');
      await tester.ensureVisible(find.byKey(turnBmKey));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, turnBmKey).icon, Icons.bookmark_border_rounded);
      await tester.tap(find.byKey(turnBmKey));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, turnBmKey).icon, Icons.bookmark_rounded);

      // Save whole AI chat session
      const sessionBmKey = Key('guidance_bookmark_session_button');
      expect(_bookmarkIconOf(tester, sessionBmKey).icon, Icons.bookmark_border_rounded);
      await tester.tap(find.byKey(sessionBmKey));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, sessionBmKey).icon, Icons.bookmark_rounded);

      // Expand sources & save cited passage
      await tester.ensureVisible(find.byKey(const Key('toggle_sources_0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('toggle_sources_0')));
      await tester.pumpAndSettle();
      const citBmKey = Key('guidance_citation_bookmark_SYN-TR-YEIS-001');
      await tester.ensureVisible(find.byKey(citBmKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(citBmKey));
      await tester.pumpAndSettle();
      expect(_bookmarkIconOf(tester, citBmKey).icon, Icons.bookmark_rounded);

      // Switch to SavedPage -> all 3 items visible with filters & Turkish search
      await tester.tap(find.text('Kaydedilenler'));
      await tester.pumpAndSettle();
      expect(find.text('Tümü (3)'), findsOneWidget);
      expect(find.text('Bölümler (1)'), findsOneWidget);
      expect(find.text('AI Sohbet & Yanıtları (2)'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('saved_filter_ai')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('saved_filter_ai')));
      await tester.pumpAndSettle();
      expect(find.text('AI Yanıtı'), findsOneWidget);
      expect(find.textContaining('AI Sohbeti ·'), findsOneWidget);

      // Turkish diacritic-insensitive search ("umutsuzluk" -> matches question)
      await tester.enterText(
        find.byKey(const Key('saved_search_input')),
        'gecim sikintisi',
      );
      await tester.pumpAndSettle();
      expect(find.text('AI Yanıtı'), findsOneWidget);

      // Clear search and open saved AI reply detail sheet
      await tester.enterText(find.byKey(const Key('saved_search_input')), '');
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI Yanıtı'));
      await tester.pumpAndSettle();
      expect(find.text('Kayıtlı AI Yanıtı'), findsOneWidget);
      expect(find.text('Dayanak Kaynaklar'), findsOneWidget);
      expect(find.byKey(const Key('saved_turn_open_in_chat_button')), findsOneWidget);

      // Tap "Sohbette Aç" -> jumps straight to "Sor" tab with session open
      await tester.ensureVisible(
        find.byKey(const Key('saved_turn_open_in_chat_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('saved_turn_open_in_chat_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('companion_bubble_0')), findsOneWidget);

      // Open ChatHistorySheet -> try deleting bookmarked session -> confirmation dialog appears
      await tester.tap(find.byKey(const Key('guidance_history_button')));
      await tester.pumpAndSettle();
      final sessions = ((await vault.listChatSessions())
              as Success<List<ChatSessionSummary>, DomainFailure>)
          .value;
      expect(sessions.length, 1);
      final sid = sessions.first.sessionId;

      await tester.tap(find.byKey(Key('delete_chat_$sid')));
      await tester.pumpAndSettle();
      expect(find.text('Kayıtlı Sohbeti Sil?'), findsOneWidget);

      // Cancel -> session remains intact
      await tester.tap(find.text('Vazgeç'));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('chat_session_item_$sid')), findsOneWidget);

      // Delete again & confirm -> session & saved whole chat removed, saved individual AI reply SURVIVES!
      await tester.tap(find.byKey(Key('delete_chat_$sid')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm_delete_saved_chat_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('chat_session_item_$sid')), findsNothing);

      await tester.tap(find.byTooltip('Kapat'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kaydedilenler'));
      await tester.pumpAndSettle();
      expect(find.text('AI Sohbet & Yanıtları (1)'), findsOneWidget);
      expect(find.byKey(Key('saved_chat_session_item_$sid')), findsNothing);

      await tester.ensureVisible(find.text('AI Yanıtı'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI Yanıtı'));
      await tester.pumpAndSettle();
      expect(find.text('Kayıtlı AI Yanıtı'), findsOneWidget);
      expect(find.byKey(const Key('saved_turn_open_in_chat_button')), findsNothing);
      expect(find.textContaining('bağımsız kopya'), findsOneWidget);
    },
  );

  test(
    'SavedVaultBackupCodec round-trips v2 payload (books, passages, AI turns, AI chats) and supports legacy v1 backups',
    () async {
      final sourceVault = SqlitePersonalVaultRepository.inMemory();
      addTearDown(sourceVault.close);

      final t1 = DateTime.utc(2026, 12, 22, 10, 0);
      await sourceVault.saveBookmark(
        UserBookmark(
          bookmarkId: 'bm-1',
          passageId: PassageId('SYN-TR-YEIS-001'),
          editionId: 'ED-TR-01',
          createdAtUtc: t1,
          label: 'Yeis Pasajı',
        ),
      );
      await sourceVault.saveBook(
        SavedBook(
          bookBookmarkId: 'book-WORK-SOZLER-tr',
          workId: 'WORK-SOZLER',
          langCode: 'tr',
          workTitle: 'Sözler',
          editionId: 'ED-TR-01',
          createdAtUtc: t1,
        ),
      );
      await sourceVault.upsertChatSession(
        sessionId: 'sess-backup',
        title: 'Tevekkül Sohbeti',
        createdAtUtc: t1,
        updatedAtUtc: t1,
      );
      await sourceVault.saveChatTurn(
        StoredChatTurn(
          turnId: 'sess-backup-0',
          sessionId: 'sess-backup',
          turnIndex: 0,
          questionText: 'Tevekkül nedir?',
          replyText: 'Esbaba riayet edip neticeyi Allah\'a bırakmaktır.',
          answerKind: 'verified_bridge',
          citedPassageIds: <PassageId>[PassageId('SYN-TR-YEIS-001')],
          anchorThemeCodes: const <String>['tevekkul'],
          anchorUserText: 'Tevekkül nedir?',
          shownPassageIds: <PassageId>[PassageId('SYN-TR-YEIS-001')],
          shownCardIds: const <String>[],
          createdAtUtc: t1,
        ),
      );
      await sourceVault.saveChatSessionBookmark(
        sessionId: 'sess-backup',
        savedAtUtc: t1,
      );
      await sourceVault.saveChatTurnBookmark(
        SavedChatTurn(
          savedTurnId: 'saved-turn-sess-backup-0',
          sessionId: 'sess-backup',
          turnIndex: 0,
          sessionTitle: 'Tevekkül Sohbeti',
          questionText: 'Tevekkül nedir?',
          replyText: 'Esbaba riayet edip neticeyi Allah\'a bırakmaktır.',
          citedPassageIds: <PassageId>[PassageId('SYN-TR-YEIS-001')],
          savedAtUtc: t1,
        ),
      );

      final encoded = await SavedVaultBackupCodec.encodeBackupPayload(
        bookmarks: ((await sourceVault.listBookmarks())
                as Success<List<UserBookmark>, DomainFailure>)
            .value,
        savedBooks: ((await sourceVault.listSavedBooks())
                as Success<List<SavedBook>, DomainFailure>)
            .value,
        savedChatTurns: ((await sourceVault.listSavedChatTurns())
                as Success<List<SavedChatTurn>, DomainFailure>)
            .value,
        savedChatSessions: ((await sourceVault.listSavedChatSessions())
                as Success<List<SavedChatSession>, DomainFailure>)
            .value,
        chatHistoryPort: sourceVault,
      );
      final parsed = jsonDecode(encoded) as Map<String, Object?>;
      expect(parsed['payload_version'], 2);

      // Restore into a fresh vault
      final targetVault = SqlitePersonalVaultRepository.inMemory();
      addTearDown(targetVault.close);
      await SavedVaultBackupCodec.restoreBackupPayload(
        encoded,
        vaultPort: targetVault,
        chatHistoryPort: targetVault,
      );

      expect(
        ((await targetVault.listBookmarks())
                as Success<List<UserBookmark>, DomainFailure>)
            .value
            .length,
        1,
      );
      expect(
        ((await targetVault.listSavedBooks())
                as Success<List<SavedBook>, DomainFailure>)
            .value
            .length,
        1,
      );
      expect(
        ((await targetVault.listSavedChatTurns())
                as Success<List<SavedChatTurn>, DomainFailure>)
            .value
            .length,
        1,
      );
      final restoredSessions = ((await targetVault.listSavedChatSessions())
              as Success<List<SavedChatSession>, DomainFailure>)
          .value;
      expect(restoredSessions.length, 1);
      expect(restoredSessions.first.turnCount, 1);

      // Legacy v1 payload (only bookmarks) restores cleanly
      final legacyVault = SqlitePersonalVaultRepository.inMemory();
      addTearDown(legacyVault.close);
      await SavedVaultBackupCodec.restoreBackupPayload(
        jsonEncode(<String, Object?>{
          'bookmarks': <Map<String, Object?>>[
            <String, Object?>{
              'bookmark_id': 'legacy-bm',
              'passage_id': 'SYN-TR-YEIS-001',
              'edition_id': 'ED-TR-01',
              'label': 'Eski Yer İmi',
            },
          ],
        }),
        vaultPort: legacyVault,
        chatHistoryPort: legacyVault,
      );
      final legacyBms = ((await legacyVault.listBookmarks())
              as Success<List<UserBookmark>, DomainFailure>)
          .value;
      expect(legacyBms.length, 1);
      expect(legacyBms.first.label, 'Eski Yer İmi');
    },
  );

  for (final size in <Size>[
    const Size(320, 568),
    const Size(390, 844),
    const Size(1024, 768),
  ]) {
    testWidgets(
      'Zero overflow across Library, Reader, Guidance, History, Saved, and Reply Detail at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final vault = SqlitePersonalVaultRepository.inMemory();
        addTearDown(vault.close);
        final locator = MobileBootstrap.createLocator(
          inferenceEngine: _FakeGuidanceLlm(),
          personalVaultOverride: vault,
          chatHistoryOverride: vault,
          telemetryOverride: const _StaticTelemetry(),
        );

        await tester.pumpWidget(RisaleNurAiApp(locator: locator));
        await tester.pumpAndSettle();

        // Library
        await tester.tap(find.text('Kitaplar'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Reader
        await tester.tap(find.text('Ana Sayfa'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('home_read_now_button')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        Navigator.of(tester.element(find.byKey(const Key('reader_toc_button'))))
            .pop();
        await tester.pumpAndSettle();

        // Guidance active chat + bookmark session & turn + expanded sources
        await tester.tap(find.text('Sor'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('guidance_narrative_input')),
          'Sabır nedir?',
        );
        await tester.tap(find.byKey(const Key('guidance_submit_button')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const Key('guidance_bookmark_session_button')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('guidance_bookmark_turn_0')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('guidance_bookmark_turn_0')));
        await tester.pumpAndSettle();
        if (find.byKey(const Key('toggle_sources_0')).evaluate().isNotEmpty) {
          await tester.ensureVisible(find.byKey(const Key('toggle_sources_0')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('toggle_sources_0')));
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);

        // History sheet
        await tester.tap(find.byKey(const Key('guidance_history_button')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Kapat'));
        await tester.pumpAndSettle();

        // Saved populated + detail sheet
        await tester.tap(find.text('Kaydedilenler'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('AI Yanıtı'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
