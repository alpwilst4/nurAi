import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:vault_domain/vault_domain.dart';

import '../../services/edge_worker_http_clients.dart';
import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';
import 'saved_vault_backup_codec.dart';

enum _SavedFilter { all, books, passages, ai }

sealed class _SavedFeedItem {
  const _SavedFeedItem({required this.timestampUtc});

  final DateTime timestampUtc;
}

final class _SavedBookItem extends _SavedFeedItem {
  _SavedBookItem(this.book) : super(timestampUtc: book.createdAtUtc);

  final SavedBook book;
}

final class _SavedPassageItem extends _SavedFeedItem {
  _SavedPassageItem(this.bookmark) : super(timestampUtc: bookmark.createdAtUtc);

  final UserBookmark bookmark;
}

final class _SavedChatSessionItem extends _SavedFeedItem {
  _SavedChatSessionItem(this.session) : super(timestampUtc: session.savedAtUtc);

  final SavedChatSession session;
}

final class _SavedChatTurnItem extends _SavedFeedItem {
  _SavedChatTurnItem(this.turn) : super(timestampUtc: turn.savedAtUtc);

  final SavedChatTurn turn;
}

class SavedPage extends StatefulWidget {
  const SavedPage({
    super.key,
    required this.vaultPort,
    required this.vaultCryptoPort,
    required this.corpusReadPort,
    required this.vaultRevision,
    required this.onOpenReader,
    this.chatHistoryPort,
    this.onVaultChanged,
    this.onOpenChatSession,
    this.e2eeSyncClient,
  });

  final PersonalVaultPort vaultPort;
  final VaultCryptoPort vaultCryptoPort;
  final CorpusReadPort corpusReadPort;
  final ValueNotifier<int> vaultRevision;
  final void Function({
    required String workId,
    PassageId? initialPassageId,
    String? langCode,
  }) onOpenReader;
  final ChatHistoryPort? chatHistoryPort;
  final VoidCallback? onVaultChanged;
  final void Function({
    required String sessionId,
    int? targetTurnIndex,
  })? onOpenChatSession;
  final E2eeSyncClientPort? e2eeSyncClient;

  @override
  State<SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends State<SavedPage> {
  final TextEditingController _searchController = TextEditingController();
  final TurkishTextNormalizer _normalizer = const TurkishTextNormalizer();

  List<UserBookmark> _bookmarks = const <UserBookmark>[];
  List<SavedBook> _savedBooks = const <SavedBook>[];
  List<SavedChatSession> _savedSessions = const <SavedChatSession>[];
  List<SavedChatTurn> _savedTurns = const <SavedChatTurn>[];
  _SavedFilter _activeFilter = _SavedFilter.all;
  String _searchQuery = '';
  bool _loading = true;

  int get _totalCount =>
      _bookmarks.length +
      _savedBooks.length +
      _savedSessions.length +
      _savedTurns.length;

  int get _aiCount => _savedSessions.length + _savedTurns.length;

  @override
  void initState() {
    super.initState();
    widget.vaultRevision.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    widget.vaultRevision.removeListener(_refresh);
    _searchController.dispose();
    super.dispose();
  }

  void _notifyVaultChanged() {
    if (widget.onVaultChanged != null) {
      widget.onVaultChanged!.call();
    } else {
      widget.vaultRevision.value++;
    }
  }

  Future<void> _refresh() async {
    final results = await Future.wait<Object>(<Future<Object>>[
      widget.vaultPort.listBookmarks(),
      widget.vaultPort.listSavedBooks(),
      widget.vaultPort.listSavedChatSessions(),
      widget.vaultPort.listSavedChatTurns(),
    ]);
    if (!mounted) return;
    final bmRes = results[0] as Result<List<UserBookmark>, DomainFailure>;
    final bookRes = results[1] as Result<List<SavedBook>, DomainFailure>;
    final sessRes = results[2] as Result<List<SavedChatSession>, DomainFailure>;
    final turnRes = results[3] as Result<List<SavedChatTurn>, DomainFailure>;

    setState(() {
      _bookmarks = bmRes.fold(onSuccess: (v) => v, onFailure: (_) => _bookmarks);
      _savedBooks =
          bookRes.fold(onSuccess: (v) => v, onFailure: (_) => _savedBooks);
      _savedSessions =
          sessRes.fold(onSuccess: (v) => v, onFailure: (_) => _savedSessions);
      _savedTurns =
          turnRes.fold(onSuccess: (v) => v, onFailure: (_) => _savedTurns);
      _loading = false;
    });
  }

  static String _inferLangCode(String editionId) {
    final upper = editionId.toUpperCase();
    if (upper.contains('-AR-') || upper.startsWith('ED-AR')) return 'ar';
    if (upper.contains('-EN-') || upper.startsWith('ED-EN')) return 'en';
    return 'tr';
  }

  Future<void> _openBookmark(UserBookmark bm) async {
    final passageRes = await widget.corpusReadPort.getPassageById(bm.passageId);
    if (!mounted) return;
    passageRes.fold(
      onSuccess: (passage) => widget.onOpenReader(
        workId: passage.workId,
        initialPassageId: passage.id,
        langCode: _inferLangCode(passage.editionId),
      ),
      onFailure: (_) {},
    );
  }

  Future<void> _deleteBookmark(String id) async {
    await widget.vaultPort.deleteBookmark(id);
    _notifyVaultChanged();
    await _refresh();
  }

  Future<void> _deleteSavedBook(String id) async {
    await widget.vaultPort.deleteSavedBook(id);
    _notifyVaultChanged();
    await _refresh();
  }

  Future<void> _deleteSavedChatSession(String sessionId) async {
    await widget.vaultPort.deleteChatSessionBookmark(sessionId);
    _notifyVaultChanged();
    await _refresh();
  }

  Future<void> _deleteSavedChatTurn(String savedTurnId) async {
    await widget.vaultPort.deleteSavedChatTurn(savedTurnId);
    _notifyVaultChanged();
    await _refresh();
  }

  Future<void> _openSavedTurnDetail(SavedChatTurn turn) async {
    AppResponsive.dismissKeyboard();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _SavedAiReplyDetailSheet(
        turn: turn,
        corpusReadPort: widget.corpusReadPort,
        chatHistoryPort: widget.chatHistoryPort,
        onOpenReader: widget.onOpenReader,
        onOpenChatSession: widget.onOpenChatSession,
        onRemove: () => _deleteSavedChatTurn(turn.savedTurnId),
      ),
    );
  }

  List<_SavedFeedItem> _buildFilteredItems() {
    final normQ = _normalizer.normalize(_searchQuery);
    bool matchesQuery(Iterable<String?> fields) {
      if (normQ.isEmpty) return true;
      for (final f in fields) {
        if (f != null &&
            f.isNotEmpty &&
            _normalizer.normalize(f).contains(normQ)) {
          return true;
        }
      }
      return false;
    }

    final items = <_SavedFeedItem>[];
    if (_activeFilter == _SavedFilter.all ||
        _activeFilter == _SavedFilter.books) {
      for (final b in _savedBooks) {
        if (matchesQuery(<String?>[b.workTitle, b.langCode])) {
          items.add(_SavedBookItem(b));
        }
      }
    }
    if (_activeFilter == _SavedFilter.all ||
        _activeFilter == _SavedFilter.passages) {
      for (final bm in _bookmarks) {
        if (matchesQuery(<String?>[bm.label, bm.passageId.value])) {
          items.add(_SavedPassageItem(bm));
        }
      }
    }
    if (_activeFilter == _SavedFilter.all || _activeFilter == _SavedFilter.ai) {
      for (final s in _savedSessions) {
        if (matchesQuery(<String?>[s.title, s.lastMessagePreview])) {
          items.add(_SavedChatSessionItem(s));
        }
      }
      for (final t in _savedTurns) {
        if (matchesQuery(
          <String?>[t.sessionTitle, t.questionText, t.replyText],
        )) {
          items.add(_SavedChatTurnItem(t));
        }
      }
    }

    items.sort((a, b) => b.timestampUtc.compareTo(a.timestampUtc));
    return items;
  }

  Future<void> _createEncryptedBackup() async {
    final recoveryCode = widget.vaultCryptoPort.generateRecoveryCode();
    final snapshotJson = await SavedVaultBackupCodec.encodeBackupPayload(
      bookmarks: _bookmarks,
      savedBooks: _savedBooks,
      savedChatTurns: _savedTurns,
      savedChatSessions: _savedSessions,
      chatHistoryPort: widget.chatHistoryPort,
    );

    final vaultId = 'vault-${DateTime.now().millisecondsSinceEpoch}';
    final encRes = await widget.vaultCryptoPort.encryptSnapshot(
      vaultId: vaultId,
      revision: 1,
      recoveryCode: recoveryCode,
      plaintextJson: snapshotJson,
    );

    if (!mounted) return;
    if (encRes
        case FailureResult<EncryptedVaultEnvelope, DomainFailure>(
          :final failure,
        )) {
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
        chatHistoryPort: widget.chatHistoryPort,
        e2eeSyncClient: widget.e2eeSyncClient,
        onRestored: () async {
          _notifyVaultChanged();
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

  Widget _buildFilterChip({
    required Key key,
    required String label,
    required _SavedFilter filter,
  }) {
    return ChoiceChip(
      key: key,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      label: Text(label),
      selected: _activeFilter == filter,
      onSelected: (_) => setState(() => _activeFilter = filter),
    );
  }

  Widget _buildTypeBadge(ThemeData theme, String label, {Color? bg, Color? fg}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: bg ?? theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: fg ?? theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildFeedCard(ThemeData theme, _SavedFeedItem item) {
    switch (item) {
      case _SavedBookItem(:final book):
        return Card(
          key: Key('saved_book_item_${book.workId}_${book.langCode}'),
          child: ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 4,
            ),
            leading: Icon(
              Icons.menu_book_rounded,
              color: theme.colorScheme.onSurface,
            ),
            title: Text(
              book.workTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _buildTypeBadge(
                  theme,
                  'Kitap · ${book.langCode.toUpperCase()}',
                  bg: theme.colorScheme.primaryContainer,
                  fg: theme.colorScheme.onPrimaryContainer,
                ),
              ),
            ),
            onTap: () => widget.onOpenReader(
              workId: book.workId,
              langCode: book.langCode,
            ),
            trailing: IconButton(
              tooltip: 'Kaldır',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
              onPressed: () => _deleteSavedBook(book.bookBookmarkId),
            ),
          ),
        );
      case _SavedPassageItem(:final bookmark):
        return Card(
          key: Key('saved_passage_item_${bookmark.passageId.value}'),
          child: ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 4,
            ),
            leading: Icon(
              Icons.bookmark_rounded,
              color: theme.colorScheme.onSurface,
            ),
            title: Text(
              bookmark.label ?? bookmark.passageId.value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _buildTypeBadge(theme, 'Bölüm'),
              ),
            ),
            onTap: () => _openBookmark(bookmark),
            trailing: IconButton(
              tooltip: 'Kaldır',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
              onPressed: () => _deleteBookmark(bookmark.bookmarkId),
            ),
          ),
        );
      case _SavedChatSessionItem(:final session):
        return Card(
          key: Key('saved_chat_session_item_${session.sessionId}'),
          child: ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 4,
            ),
            leading: Icon(
              Icons.forum_rounded,
              color: theme.colorScheme.onSurface,
            ),
            title: Text(
              session.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _buildTypeBadge(
                    theme,
                    'AI Sohbeti · ${session.turnCount} mesaj',
                    bg: theme.colorScheme.secondaryContainer,
                    fg: theme.colorScheme.onSecondaryContainer,
                  ),
                  if (session.lastMessagePreview.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      session.lastMessagePreview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            onTap: widget.onOpenChatSession == null
                ? null
                : () => widget.onOpenChatSession!(sessionId: session.sessionId),
            trailing: IconButton(
              tooltip: 'Kaldır',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
              onPressed: () => _deleteSavedChatSession(session.sessionId),
            ),
          ),
        );
      case _SavedChatTurnItem(:final turn):
        return Card(
          key: Key('saved_chat_turn_item_${turn.savedTurnId}'),
          child: ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 4,
            ),
            leading: Icon(
              Icons.auto_awesome_rounded,
              color: theme.colorScheme.onSurface,
            ),
            title: Text(
              turn.questionText.trim().isNotEmpty
                  ? turn.questionText
                  : (turn.sessionTitle ?? 'Kayıtlı AI Yanıtı'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _buildTypeBadge(
                    theme,
                    'AI Yanıtı',
                    bg: theme.colorScheme.secondaryContainer,
                    fg: theme.colorScheme.onSecondaryContainer,
                  ),
                  if (turn.replyText.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      turn.replyText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            onTap: () => _openSavedTurnDetail(turn),
            trailing: IconButton(
              tooltip: 'Kaldır',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
              onPressed: () => _deleteSavedChatTurn(turn.savedTurnId),
            ),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final filteredItems = _buildFilteredItems();

    return CalmContentFrame(
      maxWidth: 860,
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.fromLTRB(
            layout.horizontalPadding,
            12,
            layout.horizontalPadding,
            20,
          ),
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Kaydedilenler',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Kitaplar, bölümler ve AI sohbetleriniz yalnızca cihazınızda saklanır.',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Yenile',
                  visualDensity: VisualDensity.compact,
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (!_loading && _totalCount > 0) ...<Widget>[
              TextField(
                key: const Key('saved_search_input'),
                controller: _searchController,
                autofocus: false,
                textInputAction: TextInputAction.search,
                onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                onSubmitted: (_) => AppResponsive.dismissKeyboard(),
                onChanged: (v) => setState(() => _searchQuery = v),
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  hintText: 'Kaydedilenlerde ara...',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _searchQuery.isNotEmpty
                      ? IconButton(
                          tooltip: 'Temizle',
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _searchQuery = '');
                          },
                        )
                      : null,
                ),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: <Widget>[
                    _buildFilterChip(
                      key: const Key('saved_filter_all'),
                      label: 'Tümü ($_totalCount)',
                      filter: _SavedFilter.all,
                    ),
                    const SizedBox(width: 6),
                    _buildFilterChip(
                      key: const Key('saved_filter_books'),
                      label: 'Kitaplar (${_savedBooks.length})',
                      filter: _SavedFilter.books,
                    ),
                    const SizedBox(width: 6),
                    _buildFilterChip(
                      key: const Key('saved_filter_passages'),
                      label: 'Bölümler (${_bookmarks.length})',
                      filter: _SavedFilter.passages,
                    ),
                    const SizedBox(width: 6),
                    _buildFilterChip(
                      key: const Key('saved_filter_ai'),
                      label: 'AI Sohbet & Yanıtları ($_aiCount)',
                      filter: _SavedFilter.ai,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (_loading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              )
            else if (_totalCount == 0)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: <Widget>[
                      Icon(
                        Icons.bookmark_border_rounded,
                        size: 36,
                        color: theme.colorScheme.outline,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Henüz kaydedilmiş bir içerik yok',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Kitaplar, okuduğunuz bölümler ve AI sohbet yanıtlarında Kaydet simgesine dokunarak burada toplayabilirsiniz.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else if (filteredItems.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Text(
                    'Bu filtre veya arama için kayıt bulunamadı.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ),
              )
            else
              ...filteredItems.map(
                (item) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _buildFeedCard(theme, item),
                ),
              ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: EdgeInsets.all(layout.isExtraCompact ? 12 : 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Şifreli Yedekleme',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Kitap, bölüm ve AI kayıtlarınızı yalnızca kurtarma kodunuzla açılan şifreli yedek olarak dışa aktarabilir veya geri yükleyebilirsiniz.',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: <Widget>[
                        OutlinedButton.icon(
                          key: const Key('saved_e2ee_backup_button'),
                          onPressed: _createEncryptedBackup,
                          icon: const Icon(
                            Icons.enhanced_encryption_outlined,
                            size: 18,
                          ),
                          label: const Text('Şifreli Yedek Oluştur'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('saved_e2ee_restore_button'),
                          onPressed: _openRestoreDialog,
                          icon: const Icon(Icons.restore_rounded, size: 18),
                          label: const Text('Yedekten Geri Yükle'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SavedAiReplyDetailSheet extends StatefulWidget {
  const _SavedAiReplyDetailSheet({
    required this.turn,
    required this.corpusReadPort,
    required this.onOpenReader,
    required this.onRemove,
    this.chatHistoryPort,
    this.onOpenChatSession,
  });

  final SavedChatTurn turn;
  final CorpusReadPort corpusReadPort;
  final ChatHistoryPort? chatHistoryPort;
  final void Function({
    required String workId,
    PassageId? initialPassageId,
    String? langCode,
  }) onOpenReader;
  final void Function({
    required String sessionId,
    int? targetTurnIndex,
  })? onOpenChatSession;
  final Future<void> Function() onRemove;

  @override
  State<_SavedAiReplyDetailSheet> createState() =>
      _SavedAiReplyDetailSheetState();
}

class _SavedAiReplyDetailSheetState extends State<_SavedAiReplyDetailSheet> {
  List<Passage> _citedPassages = const <Passage>[];
  bool _sourceSessionExists = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadContext();
  }

  Future<void> _loadContext() async {
    List<Passage> passages = const <Passage>[];
    if (widget.turn.citedPassageIds.isNotEmpty) {
      final pRes = await widget.corpusReadPort
          .getPassagesByIds(widget.turn.citedPassageIds);
      if (pRes case Success<List<Passage>, DomainFailure>(:final value)) {
        passages = value;
      }
    }

    var sessionExists = false;
    final sid = widget.turn.sessionId;
    if (sid != null && sid.isNotEmpty && widget.chatHistoryPort != null) {
      final sRes = await widget.chatHistoryPort!.loadChatSession(sid);
      if (sRes
          case Success<StoredChatSession?, DomainFailure>(:final value)
          when value != null) {
        sessionExists = true;
      }
    }

    if (!mounted) return;
    setState(() {
      _citedPassages = passages;
      _sourceSessionExists = sessionExists;
      _loading = false;
    });
  }

  static String _inferLangCode(String editionId) {
    final upper = editionId.toUpperCase();
    if (upper.contains('-AR-') || upper.startsWith('ED-AR')) return 'ar';
    if (upper.contains('-EN-') || upper.startsWith('ED-EN')) return 'en';
    return 'tr';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final turn = widget.turn;
    final canOpenInChat = _sourceSessionExists &&
        turn.sessionId != null &&
        widget.onOpenChatSession != null;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: layout.modalMaxHeight(fraction: 0.88),
        maxWidth: 720,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            layout.horizontalPadding,
            4,
            layout.horizontalPadding,
            24,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    Icons.auto_awesome_rounded,
                    size: 20,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Kayıtlı AI Yanıtı',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Kapat',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (turn.questionText.trim().isNotEmpty) ...<Widget>[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    turn.questionText,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: SelectableText(
                    turn.replyText,
                    style: theme.textTheme.bodyLarge?.copyWith(height: 1.62),
                  ),
                ),
              ),
              if (_loading) ...<Widget>[
                const SizedBox(height: 14),
                const Center(child: CircularProgressIndicator()),
              ] else ...<Widget>[
                if (_citedPassages.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 14),
                  Text(
                    'Dayanak Kaynaklar',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ..._citedPassages.map(
                    (p) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        color: theme.colorScheme.surfaceContainerLow,
                        child: ListTile(
                          dense: true,
                          title: Text(
                            p.workTitle,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          subtitle: Text(
                            p.chapterPath,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: TextButton.icon(
                            onPressed: () {
                              Navigator.of(context).pop();
                              widget.onOpenReader(
                                workId: p.workId,
                                initialPassageId: p.id,
                                langCode: _inferLangCode(p.editionId),
                              );
                            },
                            icon: const Icon(Icons.menu_book_outlined, size: 16),
                            label: const Text('Kitapta Aç'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (canOpenInChat)
                  FilledButton.icon(
                    key: const Key('saved_turn_open_in_chat_button'),
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onOpenChatSession!(
                        sessionId: turn.sessionId!,
                        targetTurnIndex: turn.turnIndex,
                      );
                    },
                    icon: const Icon(Icons.forum_outlined, size: 18),
                    label: const Text('Sohbette Aç'),
                  )
                else if (turn.sessionId != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      'Kaynak sohbet Eski Sohbetler\'den silinmiş; bu yanıt bağımsız kopya olarak güvende tutuluyor.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.of(context).pop();
                    await widget.onRemove();
                  },
                  icon: const Icon(Icons.bookmark_remove_outlined, size: 18),
                  label: const Text('Kayıttan Kaldır'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _RestoreEncryptedVaultDialog extends StatefulWidget {
  const _RestoreEncryptedVaultDialog({
    required this.vaultCryptoPort,
    required this.vaultPort,
    required this.onRestored,
    this.chatHistoryPort,
    this.e2eeSyncClient,
  });

  final VaultCryptoPort vaultCryptoPort;
  final PersonalVaultPort vaultPort;
  final ChatHistoryPort? chatHistoryPort;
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
  final Object _restoreTapRegionGroupId = Object();
  String? _errorText;
  bool _restoring = false;

  @override
  void dispose() {
    _recoveryController.dispose();
    _payloadOrVaultIdController.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    AppResponsive.dismissKeyboard();
    final code = _recoveryController.text.trim();
    final input = _payloadOrVaultIdController.text.trim();
    if (code.isEmpty || input.isEmpty) {
      setState(
        () => _errorText =
            'Kurtarma kodu ve şifreli paket/kasa kimliği gerekli.',
      );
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
      if (dlRes
          case FailureResult<EncryptedVaultEnvelope, DomainFailure>(
            :final failure,
          )) {
        if (!mounted) return;
        setState(() {
          _restoring = false;
          _errorText = failure.message;
        });
        return;
      }
      envelope =
          (dlRes as Success<EncryptedVaultEnvelope, DomainFailure>).value;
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
        _errorText =
            'Şifre çözülemedi (yanlış kurtarma kodu?): ${failure.message}';
      });
      return;
    }

    try {
      await SavedVaultBackupCodec.restoreBackupPayload(
        (decRes as Success<String, DomainFailure>).value,
        vaultPort: widget.vaultPort,
        chatHistoryPort: widget.chatHistoryPort,
      );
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
    return KeyboardDismissScope(
      child: AlertDialog(
        title: const Text('Şifreli Yedeği Geri Yükle'),
        content: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: TapRegion(
            groupId: _restoreTapRegionGroupId,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TextField(
                  key: const Key('restore_recovery_code_input'),
                  controller: _recoveryController,
                  groupId: _restoreTapRegionGroupId,
                  autofocus: false,
                  textInputAction: TextInputAction.next,
                  onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                  decoration: const InputDecoration(
                    labelText: 'Kurtarma Kodu (NURAI-...)',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('restore_envelope_input'),
                  controller: _payloadOrVaultIdController,
                  groupId: _restoreTapRegionGroupId,
                  autofocus: false,
                  minLines: 2,
                  maxLines: 4,
                  onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                  decoration: const InputDecoration(
                    labelText: 'Şifreli JSON Paketi veya Kasa Kimliği',
                  ),
                ),
                if (_errorText != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    _errorText!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ],
              ],
            ),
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
      ),
    );
  }
}
