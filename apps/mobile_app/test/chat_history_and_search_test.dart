import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/features/guidance/guidance_page.dart';
import 'package:nurai_mobile/theme/app_theme.dart';
import 'package:nurai_mobile/theme/responsive_layout.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

Future<void> _seedSampleChats(
  SqlitePersonalVaultRepository vault,
  PassageId citedPassageId,
) async {
  final today = DateTime.now().toUtc();
  final yesterday = today.subtract(const Duration(days: 1));

  await vault.upsertChatSession(
    sessionId: 'sess-sabr',
    title: 'Hastalıkta sabır sohbeti',
    createdAtUtc: yesterday,
    updatedAtUtc: yesterday,
  );
  await vault.saveChatTurn(
    StoredChatTurn(
      turnId: 'sess-sabr-0',
      sessionId: 'sess-sabr',
      turnIndex: 0,
      questionText: 'Hastalık beni çok yordu, sabır nasıl bulunur?',
      replyText:
          'Geçmiş olsun kardeşim. Hastalıkta sabır ve rıza kalbe ferahlık verir.',
      answerKind: 'verified_bridge',
      citedPassageIds: <PassageId>[citedPassageId],
      anchorThemeCodes: const <String>['sabr'],
      anchorUserText: 'Hastalık beni çok yordu, sabır nasıl bulunur?',
      shownPassageIds: <PassageId>[citedPassageId],
      shownCardIds: const <String>[],
      continuationPivotPassageId: citedPassageId,
      createdAtUtc: yesterday,
    ),
  );
  await vault.saveChatTurn(
    StoredChatTurn(
      turnId: 'sess-sabr-1',
      sessionId: 'sess-sabr',
      turnIndex: 1,
      questionText: 'Bu konuda tevekkül nasıl yaşanır?',
      replyText:
          'Esbaba sarıldıktan sonra neticeyi Rabbimize bırakmak hakiki tevekküldür.',
      answerKind: 'verified_bridge',
      citedPassageIds: <PassageId>[citedPassageId],
      anchorThemeCodes: const <String>['sabr', 'tevekkul'],
      anchorUserText: 'Hastalık beni çok yordu, sabır nasıl bulunur?',
      shownPassageIds: <PassageId>[citedPassageId],
      shownCardIds: const <String>[],
      continuationPivotPassageId: citedPassageId,
      createdAtUtc: yesterday.add(const Duration(minutes: 3)),
    ),
  );

  await vault.upsertChatSession(
    sessionId: 'sess-sukur',
    title: 'Gelecek kaygısı ve şükür',
    createdAtUtc: today,
    updatedAtUtc: today,
  );
  await vault.saveChatTurn(
    StoredChatTurn(
      turnId: 'sess-sukur-0',
      sessionId: 'sess-sukur',
      turnIndex: 0,
      questionText: 'Yarınım için endişeleniyorum, nasıl huzur bulurum?',
      replyText:
          'Bugünün eldeki nimetlerine şükretmek kalpteki ağır yükü hafifletir.',
      answerKind: 'verified_bridge',
      citedPassageIds: <PassageId>[citedPassageId],
      anchorThemeCodes: const <String>['sukur'],
      anchorUserText: 'Yarınım için endişeleniyorum, nasıl huzur bulurum?',
      shownPassageIds: <PassageId>[citedPassageId],
      shownCardIds: const <String>[],
      continuationPivotPassageId: citedPassageId,
      createdAtUtc: today,
    ),
  );
}

void main() {
  testWidgets(
    'shows recent chats, searches across all chats with Turkish tolerance, jumps to matched turn with citations, and deletes cleanly',
    (tester) async {
      final vault = SqlitePersonalVaultRepository.inMemory();
      addTearDown(vault.close);

      final corpus = SyntheticCorpusRepository();
      final worksRes = await corpus.listWorks(langCode: 'tr');
      final works = (worksRes as Success<List<WorkSummary>, DomainFailure>).value;
      final passagesRes = await corpus.listPassagesForWork(works.first.workId);
      final passage = (passagesRes as Success<List<Passage>, DomainFailure>).value.first;

      await _seedSampleChats(vault, passage.id);

      final locator = MobileBootstrap.createLocator(
        corpusReadOverride: corpus,
        hybridSearchOverride: corpus,
        situationGraphOverride: corpus,
        lexiconOverride: corpus,
        alignmentOverride: corpus,
        personalVaultOverride: vault,
        chatHistoryOverride: vault,
      );
      final bloc = locator<GuidanceBloc>();
      addTearDown(bloc.close);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppThemeBuilder.build(const ReadingSettings()),
          home: KeyboardDismissScope(
            child: Scaffold(
              body: SafeArea(
                child: BlocProvider<GuidanceBloc>.value(
                  value: bloc,
                  child: GuidancePage(
                    onOpenReader: ({
                      required String workId,
                      PassageId? initialPassageId,
                      String? langCode,
                    }) {},
                    chatHistoryPort: locator<ChatHistoryPort>(),
                    corpusReadPort: locator<CorpusReadPort>(),
                    onOpenSettings: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Empty state preserves example prompts and displays recent local chats.
      expect(find.text('Örnek sohbet başlangıçları'), findsOneWidget);
      expect(find.text('Son Sohbetlerin'), findsOneWidget);
      expect(find.text('Gelecek kaygısı ve şükür'), findsOneWidget);
      expect(find.text('Hastalıkta sabır sohbeti'), findsOneWidget);

      // Open search directly from header search icon.
      await tester.tap(find.byKey(const Key('guidance_search_history_button')));
      await tester.pumpAndSettle();
      expect(find.text('Eski Sohbetler'), findsOneWidget);
      expect(find.text('Bugün'), findsOneWidget);
      expect(find.text('Dün'), findsOneWidget);

      // Search input should be autofocused and ready.
      final searchField = tester.widget<TextField>(
        find.byKey(const Key('chat_history_search_input')),
      );
      expect(searchField.autofocus, isTrue);

      // Unmatched query shows calm Turkish empty message.
      await tester.enterText(
        find.byKey(const Key('chat_history_search_input')),
        'kesinlikleyokboylebirsey',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('eşleşme bulunamadı'), findsOneWidget);

      // Turkish diacritic-insensitive query ("tevekkul" -> "tevekkül").
      await tester.enterText(
        find.byKey(const Key('chat_history_search_input')),
        'tevekkul',
      );
      await tester.pumpAndSettle();
      final hitFinder = find.byKey(const Key('chat_search_hit_sess-sabr_1'));
      expect(hitFinder, findsOneWidget);

      // Tap hit -> closes sheet, restores session turns, preserves Stateless Re-Grounding state.
      await tester.tap(hitFinder);
      await tester.pumpAndSettle();
      expect(find.text('Eski Sohbetler'), findsNothing);
      expect(
        find.text('Hastalık beni çok yordu, sabır nasıl bulunur?'),
        findsOneWidget,
      );
      expect(
        find.text('Bu konuda tevekkül nasıl yaşanır?'),
        findsOneWidget,
      );
      expect(bloc.state, isA<GuidanceRestored>());
      expect(bloc.state.anchorThemeCodes, contains('tevekkul'));
      expect(bloc.state.shownPassageIds, contains(passage.id));

      // Live citation passage resolved via CorpusReadPort.getPassagesByIds opens cleanly.
      final toggleSources = find.byKey(const Key('toggle_sources_0'));
      await tester.ensureVisible(toggleSources);
      await tester.pumpAndSettle();
      await tester.tap(toggleSources);
      await tester.pumpAndSettle();
      expect(find.textContaining(passage.originalText.substring(0, 20)), findsWidgets);

      // Reopen history and delete "sess-sukur".
      await tester.tap(find.byKey(const Key('guidance_history_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('delete_chat_sess-sukur')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chat_session_item_sess-sukur')), findsNothing);

      // Deleted chat must also disappear from search hits.
      await tester.enterText(
        find.byKey(const Key('chat_history_search_input')),
        'endişeleniyorum',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('eşleşme bulunamadı'), findsOneWidget);

      // Clear search and delete the CURRENTLY ACTIVE session ("sess-sabr") -> resets GuidancePage to empty state.
      await tester.enterText(
        find.byKey(const Key('chat_history_search_input')),
        '',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('delete_chat_sess-sabr')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Kapat'), findsOneWidget);
      await tester.tap(find.byTooltip('Kapat'));
      await tester.pumpAndSettle();
      expect(find.text('Örnek sohbet başlangıçları'), findsOneWidget);
      expect(find.text('Son Sohbetlerin'), findsNothing);
    },
  );

  for (final size in <Size>[
    const Size(320, 568),
    const Size(390, 844),
    const Size(1024, 768),
  ]) {
    testWidgets(
      'history sheet and active guidance header have zero overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        final vault = SqlitePersonalVaultRepository.inMemory();
        addTearDown(vault.close);

        final corpus = SyntheticCorpusRepository();
        final worksRes = await corpus.listWorks(langCode: 'tr');
        final works =
            (worksRes as Success<List<WorkSummary>, DomainFailure>).value;
        final passagesRes = await corpus.listPassagesForWork(works.first.workId);
        final passage =
            (passagesRes as Success<List<Passage>, DomainFailure>).value.first;
        await _seedSampleChats(vault, passage.id);

        final locator = MobileBootstrap.createLocator(
          corpusReadOverride: corpus,
          hybridSearchOverride: corpus,
          situationGraphOverride: corpus,
          lexiconOverride: corpus,
          alignmentOverride: corpus,
          personalVaultOverride: vault,
          chatHistoryOverride: vault,
        );
        final bloc = locator<GuidanceBloc>();
        addTearDown(bloc.close);

        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppThemeBuilder.build(const ReadingSettings()),
            home: Scaffold(
              body: SafeArea(
                child: BlocProvider<GuidanceBloc>.value(
                  value: bloc,
                  child: GuidancePage(
                    onOpenReader: ({
                      required String workId,
                      PassageId? initialPassageId,
                      String? langCode,
                    }) {},
                    chatHistoryPort: locator<ChatHistoryPort>(),
                    corpusReadPort: locator<CorpusReadPort>(),
                    onOpenSettings: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const Key('guidance_history_button')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Open a session so header shows active-turn buttons too.
        await tester.tap(find.byKey(const Key('chat_session_item_sess-sabr')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
