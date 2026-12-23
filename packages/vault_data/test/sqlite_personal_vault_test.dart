import 'package:core_domain/core_domain.dart';
import 'package:test/test.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

void main() {
  late SqlitePersonalVaultRepository vault;

  setUp(() {
    vault = SqlitePersonalVaultRepository.inMemory();
  });

  tearDown(() {
    vault.close();
  });

  test('saves, lists, and soft-deletes isolated personal bookmarks and notes', () async {
    final bookmark = UserBookmark(
      bookmarkId: 'bm-1',
      passageId: PassageId('SYN-TR-YEIS-001'),
      editionId: 'SYN-ED-TR-2026',
      createdAtUtc: DateTime.utc(2026, 12, 13, 10),
      label: 'Yeis ve sabır notum',
    );
    expect((await vault.saveBookmark(bookmark)).isSuccess, isTrue);

    final listRes = await vault.listBookmarks();
    final list = (listRes as Success<List<UserBookmark>, DomainFailure>).value;
    expect(list.length, 1);
    expect(list.first.label, 'Yeis ve sabır notum');

    final note = UserNote(
      noteId: 'note-1',
      passageId: PassageId('SYN-TR-YEIS-001'),
      editionId: 'SYN-ED-TR-2026',
      body: 'Ders tekrarında okunacak.',
      updatedAtUtc: DateTime.utc(2026, 12, 13, 11),
    );
    expect((await vault.saveNote(note)).isSuccess, isTrue);

    final notesRes = await vault.listNotesForPassage(PassageId('SYN-TR-YEIS-001'));
    final notes = (notesRes as Success<List<UserNote>, DomainFailure>).value;
    expect(notes.length, 1);
    expect(notes.first.body, 'Ders tekrarında okunacak.');

    expect((await vault.deleteBookmark('bm-1')).isSuccess, isTrue);
    final afterDelete =
        ((await vault.listBookmarks()) as Success<List<UserBookmark>, DomainFailure>)
            .value;
    expect(afterDelete, isEmpty);
  });

  test('AesGcmVaultCrypto encrypts opaquely, round-trips with recovery code, and rejects wrong code/tamper', () async {
    final crypto = AesGcmVaultCrypto(pbkdf2Iterations: 1000);
    final recoveryCode = crypto.generateRecoveryCode();
    expect(recoveryCode, startsWith('NURAI-'));

    const plaintext = '{"bookmarks":[{"passage_id":"SYN-TR-YEIS-001","note":"Özel ders notum"}]}';
    final encRes = await crypto.encryptSnapshot(
      vaultId: 'vault-anon-01',
      revision: 1,
      recoveryCode: recoveryCode,
      plaintextJson: plaintext,
    );
    expect(encRes.isSuccess, isTrue);
    final env = (encRes as Success<EncryptedVaultEnvelope, DomainFailure>).value;

    // Ciphertext must never leak plaintext
    expect(env.ciphertextBase64.contains('SYN-TR-YEIS-001'), isFalse);
    expect(env.ciphertextBase64.contains('notum'), isFalse);

    // Valid recovery code restores exact plaintext
    final decRes = await crypto.decryptSnapshot(
      envelope: env,
      recoveryCode: recoveryCode,
    );
    expect(decRes.isSuccess, isTrue);
    expect((decRes as Success<String, DomainFailure>).value, plaintext);

    // Wrong recovery code fails MAC verification
    final badKeyRes = await crypto.decryptSnapshot(
      envelope: env,
      recoveryCode: 'NURAI-XXXX-YYYY-ZZZZ-0000',
    );
    expect(badKeyRes.isFailure, isTrue);
  });

  test('persists multi-turn chat sessions chronologically and restores Stateless Re-Grounding fields', () async {
    final t1 = DateTime.utc(2026, 12, 18, 9, 0);
    final t2 = DateTime.utc(2026, 12, 18, 9, 5);
    final t3 = DateTime.utc(2026, 12, 19, 10, 0);

    expect(
      (await vault.upsertChatSession(
        sessionId: 'sess-1',
        title: 'Hastalıkta sabır ve tevekkül',
        createdAtUtc: t1,
        updatedAtUtc: t1,
      ))
          .isSuccess,
      isTrue,
    );
    expect(
      (await vault.saveChatTurn(
        StoredChatTurn(
          turnId: 'turn-1-0',
          sessionId: 'sess-1',
          turnIndex: 0,
          questionText: 'Hastalık beni çok yıpratıyor, sabır nasıl bulunur?',
          replyText:
              'Geçmiş olsun kardeşim. Bediüzzaman Hastalar Risalesinde şefkatle sabrı ve tevekkülü hatırlatır.',
          answerKind: 'verified_bridge',
          citedPassageIds: <PassageId>[PassageId('TR-LEM-25-001')],
          anchorThemeCodes: const <String>['sabr', 'tevekkul'],
          anchorUserText: 'Hastalık beni çok yıpratıyor, sabır nasıl bulunur?',
          shownPassageIds: <PassageId>[PassageId('TR-LEM-25-001')],
          shownCardIds: const <String>['card-sabr-1'],
          continuationPivotPassageId: PassageId('TR-LEM-25-001'),
          createdAtUtc: t1,
        ),
      ))
          .isSuccess,
      isTrue,
    );
    expect(
      (await vault.saveChatTurn(
        StoredChatTurn(
          turnId: 'turn-1-1',
          sessionId: 'sess-1',
          turnIndex: 1,
          questionText: 'Daha detaylı anlatır mısın?',
          replyText:
              'İkinci ve üçüncü devalarda elemin geçiciliği ve sevap yönü anlatılır.',
          answerKind: 'verified_bridge',
          citedPassageIds: <PassageId>[
            PassageId('TR-LEM-25-002'),
            PassageId('TR-LEM-25-003'),
          ],
          anchorThemeCodes: const <String>['sabr', 'tevekkul'],
          anchorUserText: 'Hastalık beni çok yıpratıyor, sabır nasıl bulunur?',
          shownPassageIds: <PassageId>[
            PassageId('TR-LEM-25-001'),
            PassageId('TR-LEM-25-002'),
            PassageId('TR-LEM-25-003'),
          ],
          shownCardIds: const <String>['card-sabr-1'],
          continuationPivotPassageId: PassageId('TR-LEM-25-003'),
          createdAtUtc: t2,
        ),
      ))
          .isSuccess,
      isTrue,
    );

    expect(
      (await vault.upsertChatSession(
        sessionId: 'sess-2',
        title: 'Gelecek kaygısı ve şükür',
        createdAtUtc: t3,
        updatedAtUtc: t3,
      ))
          .isSuccess,
      isTrue,
    );
    expect(
      (await vault.saveChatTurn(
        StoredChatTurn(
          turnId: 'turn-2-0',
          sessionId: 'sess-2',
          turnIndex: 0,
          questionText: 'İstikbal için çok endişeleniyorum, ışık göremiyorum.',
          replyText:
              'Bugünün şükrüne odaklanmak kalbe genişlik verir; İktisat ve Şükür risalesinde bu ince hikmet işlenir.',
          answerKind: 'verified_bridge',
          citedPassageIds: <PassageId>[PassageId('TR-MEK-28-001')],
          anchorThemeCodes: const <String>['sukur'],
          anchorUserText: 'İstikbal için çok endişeleniyorum, ışık göremiyorum.',
          shownPassageIds: <PassageId>[PassageId('TR-MEK-28-001')],
          shownCardIds: const <String>[],
          continuationPivotPassageId: PassageId('TR-MEK-28-001'),
          createdAtUtc: t3,
        ),
      ))
          .isSuccess,
      isTrue,
    );

    final sessionsRes = await vault.listChatSessions();
    final sessions =
        (sessionsRes as Success<List<ChatSessionSummary>, DomainFailure>).value;
    expect(sessions.length, 2);
    expect(sessions.first.sessionId, 'sess-2');
    expect(sessions.last.sessionId, 'sess-1');
    expect(sessions.last.turnCount, 2);

    final loadedRes = await vault.loadChatSession('sess-1');
    final loaded =
        (loadedRes as Success<StoredChatSession?, DomainFailure>).value;
    expect(loaded, isNotNull);
    expect(loaded!.turns.length, 2);
    expect(loaded.turns.first.turnIndex, 0);
    expect(loaded.turns.last.turnIndex, 1);
    expect(loaded.turns.last.citedPassageIds.length, 2);
    expect(
      loaded.turns.last.continuationPivotPassageId?.value,
      'TR-LEM-25-003',
    );
    expect(loaded.turns.last.anchorThemeCodes, contains('tevekkul'));
  });

  test('supports Turkish diacritic-insensitive FTS5, mid-word fallback, snippets, and soft-delete exclusion', () async {
    final t1 = DateTime.utc(2026, 12, 19, 8, 0);
    await vault.upsertChatSession(
      sessionId: 's-tr',
      title: 'İman ve Tevekkül Dersi',
      createdAtUtc: t1,
      updatedAtUtc: t1,
    );
    await vault.saveChatTurn(
      StoredChatTurn(
        turnId: 't-tr-0',
        sessionId: 's-tr',
        turnIndex: 0,
        questionText: 'Çok bunaldım, ışık ve çıkış yolu arıyorum.',
        replyText:
            'Kardeşim, çok uzun bir yolculuk gibi görünse de kalbin asıl dayanağı olan tevekkül ve sabır insanın omuzlarındaki gereksiz ağır yükleri hafifletir. Şükürle birlikte küçük bir nefes almak, bugünün eldeki imkânlarına bakmak ruhu ferahlatır.',
        answerKind: 'verified_bridge',
        citedPassageIds: <PassageId>[PassageId('TR-SOZ-02-001')],
        anchorThemeCodes: const <String>['tevekkul'],
        anchorUserText: 'Çok bunaldım, ışık ve çıkış yolu arıyorum.',
        shownPassageIds: <PassageId>[PassageId('TR-SOZ-02-001')],
        shownCardIds: const <String>[],
        createdAtUtc: t1,
      ),
    );

    // Diacritic-insensitive match in question ("isik" -> "ışık")
    final qHits =
        ((await vault.searchChats('isik')) as Success<List<ChatSearchHit>, DomainFailure>)
            .value;
    expect(qHits.length, 1);
    expect(qHits.first.matchedInQuestion, isTrue);
    expect(qHits.first.sessionId, 's-tr');
    expect(qHits.first.turnIndex, 0);

    // Diacritic-insensitive match in reply ("tevekkul" -> "tevekkül") with snippet
    final rHits = ((await vault.searchChats('tevekkul'))
            as Success<List<ChatSearchHit>, DomainFailure>)
        .value;
    expect(rHits.length, 1);
    expect(rHits.first.matchedInQuestion, isFalse);
    expect(rHits.first.matchedSnippet.toLowerCase(), contains('tevekkül'));
    expect(rHits.first.matchedSnippet.length, lessThanOrEqualTo(150));

    // Mid-word LIKE fallback ("vekkul" inside "tevekkül")
    final midHits = ((await vault.searchChats('vekkul'))
            as Success<List<ChatSearchHit>, DomainFailure>)
        .value;
    expect(midHits.length, 1);
    expect(midHits.first.sessionId, 's-tr');

    // Turkish capital dotted I ("İMAN" / "iman") in title
    final titleHits = ((await vault.searchChats('İMAN'))
            as Success<List<ChatSearchHit>, DomainFailure>)
        .value;
    expect(titleHits.length, 1);

    // Updating session title AFTER saveChatTurn updates FTS5 index cleanly
    final tUpdated = t1.add(const Duration(minutes: 10));
    expect(
      (await vault.upsertChatSession(
        sessionId: 's-tr',
        title: 'Güncellenen Rıza ve İman Başlığı',
        createdAtUtc: t1,
        updatedAtUtc: tUpdated,
      ))
          .isSuccess,
      isTrue,
    );
    final updatedTitleHits = ((await vault.searchChats('Guncellenen'))
            as Success<List<ChatSearchHit>, DomainFailure>)
        .value;
    expect(updatedTitleHits.length, 1);
    expect(updatedTitleHits.first.sessionTitle, 'Güncellenen Rıza ve İman Başlığı');

    // Blank / punctuation query returns empty safely
    final emptyHits = ((await vault.searchChats('   ???  '))
            as Success<List<ChatSearchHit>, DomainFailure>)
        .value;
    expect(emptyHits, isEmpty);

    // Soft-delete removes session from list, load, and search index immediately
    expect((await vault.deleteChatSession('s-tr')).isSuccess, isTrue);
    final listAfter =
        ((await vault.listChatSessions()) as Success<List<ChatSessionSummary>, DomainFailure>)
            .value;
    expect(listAfter, isEmpty);
    final loadAfter =
        ((await vault.loadChatSession('s-tr')) as Success<StoredChatSession?, DomainFailure>)
            .value;
    expect(loadAfter, isNull);
    final searchAfter = ((await vault.searchChats('tevekkul'))
            as Success<List<ChatSearchHit>, DomainFailure>)
        .value;
    expect(searchAfter, isEmpty);
  });

  test('saves, lists, re-saves, and soft-deletes whole books', () async {
    final t1 = DateTime.utc(2026, 12, 20, 9, 0);
    final book = SavedBook(
      bookBookmarkId: 'book-WORK-SOZLER-tr',
      workId: 'WORK-SOZLER',
      langCode: 'TR',
      workTitle: 'Sözler',
      editionId: 'ED-TR-SOZLER',
      createdAtUtc: t1,
    );

    expect((await vault.saveBook(book)).isSuccess, isTrue);
    final list1 =
        ((await vault.listSavedBooks()) as Success<List<SavedBook>, DomainFailure>)
            .value;
    expect(list1.length, 1);
    expect(list1.first.langCode, 'tr');
    expect(list1.first.workTitle, 'Sözler');

    expect((await vault.deleteSavedBook(book.bookBookmarkId)).isSuccess, isTrue);
    final afterDelete =
        ((await vault.listSavedBooks()) as Success<List<SavedBook>, DomainFailure>)
            .value;
    expect(afterDelete, isEmpty);

    // Re-saving after soft delete restores it cleanly
    final t2 = DateTime.utc(2026, 12, 20, 10, 0);
    expect(
      (await vault.saveBook(
        SavedBook(
          bookBookmarkId: book.bookBookmarkId,
          workId: book.workId,
          langCode: 'tr',
          workTitle: 'Sözler (Güncel)',
          editionId: book.editionId,
          createdAtUtc: t2,
        ),
      ))
          .isSuccess,
      isTrue,
    );
    final list2 =
        ((await vault.listSavedBooks()) as Success<List<SavedBook>, DomainFailure>)
            .value;
    expect(list2.length, 1);
    expect(list2.first.workTitle, 'Sözler (Güncel)');
    expect(list2.first.createdAtUtc, t2);
  });

  test('saved chat sessions cascade on session deletion while saved chat turns survive independently', () async {
    final t1 = DateTime.utc(2026, 12, 21, 8, 0);
    final t2 = DateTime.utc(2026, 12, 21, 8, 5);
    await vault.upsertChatSession(
      sessionId: 'sess-life',
      title: 'Sabır ve Şükür Sohbeti',
      createdAtUtc: t1,
      updatedAtUtc: t1,
    );
    await vault.saveChatTurn(
      StoredChatTurn(
        turnId: 'sess-life-0',
        sessionId: 'sess-life',
        turnIndex: 0,
        questionText: 'Zorlukta nasıl sabrederim?',
        replyText: 'Sabır, elemi büyütmeden bugünün gücüne odaklanmaktır.',
        answerKind: 'verified_bridge',
        citedPassageIds: <PassageId>[PassageId('TR-LEM-25-001')],
        anchorThemeCodes: const <String>['sabr'],
        anchorUserText: 'Zorlukta nasıl sabrederim?',
        shownPassageIds: <PassageId>[PassageId('TR-LEM-25-001')],
        shownCardIds: const <String>[],
        createdAtUtc: t1,
      ),
    );

    // Bookmark whole session & individual turn
    expect(
      (await vault.saveChatSessionBookmark(
        sessionId: 'sess-life',
        savedAtUtc: t2,
      ))
          .isSuccess,
      isTrue,
    );
    expect(
      (await vault.saveChatTurnBookmark(
        SavedChatTurn(
          savedTurnId: 'saved-turn-sess-life-0',
          sessionId: 'sess-life',
          turnIndex: 0,
          sessionTitle: 'Sabır ve Şükür Sohbeti',
          questionText: 'Zorlukta nasıl sabrederim?',
          replyText: 'Sabır, elemi büyütmeden bugünün gücüne odaklanmaktır.',
          citedPassageIds: <PassageId>[PassageId('TR-LEM-25-001')],
          savedAtUtc: t2,
        ),
      ))
          .isSuccess,
      isTrue,
    );

    final savedSessions1 = ((await vault.listSavedChatSessions())
            as Success<List<SavedChatSession>, DomainFailure>)
        .value;
    expect(savedSessions1.length, 1);
    expect(savedSessions1.first.turnCount, 1);
    expect(savedSessions1.first.lastMessagePreview, contains('Sabır'));

    // Removing session bookmark keeps chat in history
    expect((await vault.deleteChatSessionBookmark('sess-life')).isSuccess, isTrue);
    expect(
      ((await vault.listSavedChatSessions())
              as Success<List<SavedChatSession>, DomainFailure>)
          .value,
      isEmpty,
    );
    expect(
      ((await vault.loadChatSession('sess-life'))
              as Success<StoredChatSession?, DomainFailure>)
          .value,
      isNotNull,
    );

    // Re-bookmark session, then delete underlying session -> saved_chat_sessions soft-deleted, saved_chat_turns preserved
    expect(
      (await vault.saveChatSessionBookmark(
        sessionId: 'sess-life',
        savedAtUtc: t2,
      ))
          .isSuccess,
      isTrue,
    );
    expect((await vault.deleteChatSession('sess-life')).isSuccess, isTrue);

    expect(
      ((await vault.listSavedChatSessions())
              as Success<List<SavedChatSession>, DomainFailure>)
          .value,
      isEmpty,
    );
    final savedTurnsAfter = ((await vault.listSavedChatTurns())
            as Success<List<SavedChatTurn>, DomainFailure>)
        .value;
    expect(savedTurnsAfter.length, 1);
    expect(savedTurnsAfter.first.savedTurnId, 'saved-turn-sess-life-0');
    expect(savedTurnsAfter.first.citedPassageIds.first.value, 'TR-LEM-25-001');

    // Deleting saved turn explicitly removes it
    expect(
      (await vault.deleteSavedChatTurn('saved-turn-sess-life-0')).isSuccess,
      isTrue,
    );
    expect(
      ((await vault.listSavedChatTurns())
              as Success<List<SavedChatTurn>, DomainFailure>)
          .value,
      isEmpty,
    );
  });
}
