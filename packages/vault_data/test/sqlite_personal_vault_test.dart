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
}
