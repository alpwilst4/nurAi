import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:vault_domain/vault_domain.dart';

import '../../services/edge_worker_http_clients.dart';

class SavedPage extends StatefulWidget {
  const SavedPage({
    super.key,
    required this.vaultPort,
    required this.vaultCryptoPort,
    required this.corpusReadPort,
    required this.vaultRevision,
    required this.onOpenReader,
    this.e2eeSyncClient,
  });

  final PersonalVaultPort vaultPort;
  final VaultCryptoPort vaultCryptoPort;
  final CorpusReadPort corpusReadPort;
  final ValueNotifier<int> vaultRevision;
  final void Function({required String workId, PassageId? initialPassageId})
      onOpenReader;
  final E2eeSyncClientPort? e2eeSyncClient;

  @override
  State<SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends State<SavedPage> {
  List<UserBookmark> _bookmarks = const <UserBookmark>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    widget.vaultRevision.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    widget.vaultRevision.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _refresh() async {
    final res = await widget.vaultPort.listBookmarks();
    if (!mounted) return;
    res.fold(
      onSuccess: (items) => setState(() {
        _bookmarks = items;
        _loading = false;
      }),
      onFailure: (_) => setState(() => _loading = false),
    );
  }

  Future<void> _openBookmark(UserBookmark bm) async {
    final passageRes = await widget.corpusReadPort.getPassageById(bm.passageId);
    if (!mounted) return;
    passageRes.fold(
      onSuccess: (passage) => widget.onOpenReader(
        workId: passage.workId,
        initialPassageId: passage.id,
      ),
      onFailure: (_) {},
    );
  }

  Future<void> _deleteBookmark(String id) async {
    await widget.vaultPort.deleteBookmark(id);
    await _refresh();
  }

  Future<void> _createEncryptedBackup() async {
    final recoveryCode = widget.vaultCryptoPort.generateRecoveryCode();
    final snapshotJson = jsonEncode(<String, Object?>{
      'bookmarks': _bookmarks
          .map(
            (b) => <String, Object?>{
              'bookmark_id': b.bookmarkId,
              'passage_id': b.passageId.value,
              'edition_id': b.editionId,
              'label': b.label,
            },
          )
          .toList(growable: false),
    });

    final vaultId = 'vault-${DateTime.now().millisecondsSinceEpoch}';
    final encRes = await widget.vaultCryptoPort.encryptSnapshot(
      vaultId: vaultId,
      revision: 1,
      recoveryCode: recoveryCode,
      plaintextJson: snapshotJson,
    );

    if (!mounted) return;
    if (encRes case FailureResult<EncryptedVaultEnvelope, DomainFailure>(:final failure)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Şifreleme hatası: ${failure.message}')),
      );
      return;
    }

    final envelope =
        (encRes as Success<EncryptedVaultEnvelope, DomainFailure>).value;
    var syncStatusText =
        'Şifreli yedek yerel olarak oluşturuldu (eşleme sunucusu yapılandırılmadı).';
    if (widget.e2eeSyncClient != null) {
      final uploadRes = await widget.e2eeSyncClient!.uploadEncryptedEnvelope(
        envelope: envelope,
      );
      syncStatusText = uploadRes.fold(
        onSuccess: (ok) => ok.message,
        onFailure: (f) => 'Bulut eşleme uyarısı: ${f.message}',
      );
    }

    final exportedEnvelopeJson = jsonEncode(<String, Object?>{
      'vault_id': envelope.vaultId,
      'revision': envelope.revision,
      'schema_version': envelope.schemaVersion,
      'salt_base64': envelope.saltBase64,
      'nonce_base64': envelope.nonceBase64,
      'ciphertext_base64': envelope.ciphertextBase64,
      'mac_base64': envelope.macBase64,
    });

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Şifreli Yedek Hazır (AES-256-GCM)'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(syncStatusText),
              const SizedBox(height: 10),
              const Text(
                'Kurtarma Kodunuz (yalnız cihazınızda üretildi):',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              SelectableText(
                recoveryCode,
                key: const Key('e2ee_recovery_code_text'),
              ),
              const SizedBox(height: 10),
              Text(
                'Kasa Kimliği: ${envelope.vaultId}',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 6),
              const Text(
                'Uyarı: Kurtarma kodu kaybolursa şifreli yedek geri açılamaz; sunucu notlarınızı ve anahtarınızı asla bilmez.',
              ),
              const SizedBox(height: 8),
              Text(
                'Şifreli Paket Boyutu: ${envelope.ciphertextBase64.length} bayt (Base64)',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              SelectableText(
                exportedEnvelopeJson,
                key: const Key('e2ee_envelope_json_text'),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Tamam'),
          ),
        ],
      ),
    );
  }

  Future<void> _openRestoreDialog() {
    return showDialog<void>(
      context: context,
      builder: (_) => _RestoreEncryptedVaultDialog(
        vaultCryptoPort: widget.vaultCryptoPort,
        vaultPort: widget.vaultPort,
        e2eeSyncClient: widget.e2eeSyncClient,
        onRestored: () async {
          await _refresh();
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Şifreli kasa başarıyla açıldı ve geri yüklendi.'),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              Text(
                'Kaydedilenler',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: const Key('saved_e2ee_backup_button'),
                    onPressed: _createEncryptedBackup,
                    icon: const Icon(Icons.enhanced_encryption, size: 18),
                    label: const Text('Şifreli Yedek'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('saved_e2ee_restore_button'),
                    onPressed: _openRestoreDialog,
                    icon: const Icon(Icons.restore, size: 18),
                    label: const Text('Geri Yükle'),
                  ),
                  IconButton(
                    tooltip: 'Yenile',
                    onPressed: _refresh,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Yer imleri ve kişisel notlar yayın paketinden tamamen ayrı yerel user_vault.db kasasında saklanır.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          if (_loading)
            const Center(child: CircularProgressIndicator())
          else if (_bookmarks.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Henüz kaydedilmiş pasaj yok. Okuyucuda "Kaydet" düğmesine dokunarak yer imi ekleyebilirsiniz.',
                ),
              ),
            )
          else
            ..._bookmarks.map(
              (bm) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  child: ListTile(
                    title: Text(bm.label ?? bm.passageId.value),
                    subtitle: Text('Konum: ${bm.passageId.value}'),
                    onTap: () => _openBookmark(bm),
                    trailing: IconButton(
                      tooltip: 'Sil',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _deleteBookmark(bm.bookmarkId),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _RestoreEncryptedVaultDialog extends StatefulWidget {
  const _RestoreEncryptedVaultDialog({
    required this.vaultCryptoPort,
    required this.vaultPort,
    required this.onRestored,
    this.e2eeSyncClient,
  });

  final VaultCryptoPort vaultCryptoPort;
  final PersonalVaultPort vaultPort;
  final E2eeSyncClientPort? e2eeSyncClient;
  final Future<void> Function() onRestored;

  @override
  State<_RestoreEncryptedVaultDialog> createState() =>
      _RestoreEncryptedVaultDialogState();
}

class _RestoreEncryptedVaultDialogState
    extends State<_RestoreEncryptedVaultDialog> {
  final TextEditingController _recoveryController = TextEditingController();
  final TextEditingController _payloadOrVaultIdController =
      TextEditingController();
  String? _errorText;
  bool _restoring = false;

  @override
  void dispose() {
    _recoveryController.dispose();
    _payloadOrVaultIdController.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final code = _recoveryController.text.trim();
    final input = _payloadOrVaultIdController.text.trim();
    if (code.isEmpty || input.isEmpty) {
      setState(() => _errorText = 'Kurtarma kodu ve şifreli paket/kasa kimliği gerekli.');
      return;
    }

    setState(() {
      _restoring = true;
      _errorText = null;
    });

    EncryptedVaultEnvelope? envelope;
    if (input.startsWith('{')) {
      try {
        final raw = jsonDecode(input) as Map<String, Object?>;
        envelope = EncryptedVaultEnvelope(
          vaultId: (raw['vault_id'] as String?) ?? 'restored',
          revision: (raw['revision'] as num?)?.toInt() ?? 1,
          schemaVersion: (raw['schema_version'] as num?)?.toInt() ?? 1,
          saltBase64: raw['salt_base64'] as String,
          nonceBase64: raw['nonce_base64'] as String,
          ciphertextBase64: raw['ciphertext_base64'] as String,
          macBase64: raw['mac_base64'] as String,
        );
      } catch (e) {
        setState(() {
          _restoring = false;
          _errorText = 'Geçersiz şifreli JSON formatı: $e';
        });
        return;
      }
    } else if (widget.e2eeSyncClient != null &&
        widget.e2eeSyncClient!.isConfigured) {
      final dlRes = await widget.e2eeSyncClient!.downloadEncryptedEnvelope(
        vaultId: input,
      );
      if (dlRes case FailureResult<EncryptedVaultEnvelope, DomainFailure>(:final failure)) {
        if (!mounted) return;
        setState(() {
          _restoring = false;
          _errorText = failure.message;
        });
        return;
      }
      envelope = (dlRes as Success<EncryptedVaultEnvelope, DomainFailure>).value;
    } else {
      setState(() {
        _restoring = false;
        _errorText = 'Çevrimdışı modda şifreli JSON paketini yapıştırın.';
      });
      return;
    }

    final decRes = await widget.vaultCryptoPort.decryptSnapshot(
      envelope: envelope,
      recoveryCode: code,
    );
    if (!mounted) return;

    if (decRes case FailureResult<String, DomainFailure>(:final failure)) {
      setState(() {
        _restoring = false;
        _errorText = 'Şifre çözülemedi (yanlış kurtarma kodu?): ${failure.message}';
      });
      return;
    }

    try {
      final decoded = jsonDecode(
        (decRes as Success<String, DomainFailure>).value,
      ) as Map<String, Object?>;
      final list = (decoded['bookmarks'] as List<Object?>?) ?? const <Object?>[];
      for (final item in list) {
        final map = item as Map<String, Object?>;
        await widget.vaultPort.saveBookmark(
          UserBookmark(
            bookmarkId: map['bookmark_id'] as String,
            passageId: PassageId(map['passage_id'] as String),
            editionId: map['edition_id'] as String,
            createdAtUtc: DateTime.now().toUtc(),
            label: map['label'] as String?,
          ),
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop();
      await widget.onRestored();
    } catch (e) {
      setState(() {
        _restoring = false;
        _errorText = 'Yedek geri yüklenemedi: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Şifreli Yedeği Geri Yükle'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              key: const Key('restore_recovery_code_input'),
              controller: _recoveryController,
              decoration: const InputDecoration(
                labelText: 'Kurtarma Kodu (NURAI-...)',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('restore_envelope_input'),
              controller: _payloadOrVaultIdController,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Şifreli JSON Paketi veya Kasa Kimliği',
              ),
            ),
            if (_errorText != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _restoring ? null : () => Navigator.of(context).pop(),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          key: const Key('restore_confirm_button'),
          onPressed: _restoring ? null : _restore,
          child: Text(_restoring ? 'Açılıyor...' : 'Çöz ve Geri Yükle'),
        ),
      ],
    );
  }
}
