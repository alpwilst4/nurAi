import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:vault_domain/vault_domain.dart';

import '../../services/edge_worker_http_clients.dart';
import '../../theme/app_theme.dart';
import '../feedback/zero_pii_feedback_dialog.dart';

class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.workId,
    required this.corpusReadPort,
    required this.lexiconPort,
    required this.alignmentPort,
    required this.vaultPort,
    required this.audioPort,
    required this.integrityVerifier,
    required this.settingsController,
    this.initialPassageId,
    this.feedbackClient,
    this.onVaultChanged,
  });

  final String workId;
  final PassageId? initialPassageId;
  final CorpusReadPort corpusReadPort;
  final LexiconLookupPort lexiconPort;
  final PassageAlignmentPort alignmentPort;
  final PersonalVaultPort vaultPort;
  final AudioPlaybackPort audioPort;
  final CitationIntegrityVerifier integrityVerifier;
  final ReadingSettingsController settingsController;
  final ZeroPiiFeedbackClientPort? feedbackClient;
  final VoidCallback? onVaultChanged;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  List<Passage> _passages = const <Passage>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadPassages();
  }

  Future<void> _loadPassages() async {
    final res = await widget.corpusReadPort.listPassagesForWork(widget.workId);
    if (!mounted) return;
    res.fold(
      onSuccess: (items) => setState(() {
        _passages = items;
        _loading = false;
      }),
      onFailure: (_) => setState(() => _loading = false),
    );
  }

  Future<void> _openLexiconSheet(String suggestedTerm) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _LexiconSheetContent(
        initialTerm: suggestedTerm,
        lexiconPort: widget.lexiconPort,
      ),
    );
  }

  Future<void> _showNeighbors(Passage passage) async {
    final res = await widget.corpusReadPort.getNeighborPassages(
      centerId: passage.id,
      window: 1,
    );
    if (!mounted) return;
    final neighbors = res.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <Passage>[],
    );
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Text(
            'Önce ve Sonra Bağlamı',
            style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
          ),
          const SizedBox(height: 12),
          ...neighbors.map(
            (n) => Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${n.id == passage.id ? "[SEÇİLİ PASAJ] " : ""}${n.chapterPath} · ${n.pageRef}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    Text(n.originalText),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openParallelComparison(Passage passage) async {
    final res = await widget.alignmentPort.getApprovedAlignments(
      sourcePassageId: passage.id,
    );
    if (!mounted) return;
    final alignments = res.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <AlignedTranslation>[],
    );

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (ctx, constraints) {
            final isWide = constraints.maxWidth >= 640;
            final sourceCard = Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '[ÖZGÜN TÜRKÇE KAYNAK · ${passage.pageRef}]',
                      style: Theme.of(ctx).textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: Theme.of(ctx).colorScheme.primary,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Text(passage.originalText),
                  ],
                ),
              ),
            );

            final translationWidgets = alignments.isEmpty
                ? <Widget>[
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(12),
                        child: Text(
                          '[TÜRKÇE KAYNAK · ONAYLI ÇEVİRİ YOK] Bu pasaj için onaylanmış paralel çeviri bulunmuyor.',
                        ),
                      ),
                    ),
                  ]
                : alignments
                    .map(
                      (aln) => Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '[TERCÜME · ${aln.targetLangCode.toUpperCase()} · ${aln.publisherName}]',
                                style: Theme.of(ctx)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(
                                      fontWeight: FontWeight.bold,
                                      color:
                                          Theme.of(ctx).colorScheme.secondary,
                                    ),
                              ),
                              const SizedBox(height: 6),
                              Directionality(
                                textDirection: aln.isRtl
                                    ? TextDirection.rtl
                                    : TextDirection.ltr,
                                child: Text(
                                  aln.targetText,
                                  textAlign: aln.isRtl
                                      ? TextAlign.right
                                      : TextAlign.left,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                    .toList(growable: false);

            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Karşılaştırmalı Çok Dilli Okuma',
                    style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  const SizedBox(height: 10),
                  if (isWide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(child: sourceCard),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: translationWidgets,
                          ),
                        ),
                      ],
                    )
                  else ...<Widget>[
                    sourceCard,
                    const SizedBox(height: 8),
                    ...translationWidgets,
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _saveBookmark(Passage passage) async {
    final bookmark = UserBookmark(
      bookmarkId: 'bm-${passage.id.value}',
      passageId: passage.id,
      editionId: passage.editionId,
      createdAtUtc: DateTime.now().toUtc(),
      label: '${passage.workTitle} · ${passage.chapterPath} (${passage.pageRef})',
    );
    await widget.vaultPort.saveBookmark(bookmark);
    widget.onVaultChanged?.call();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Yerel kişisel kasaya (user_vault.db) kaydedildi.'),
      ),
    );
  }

  Future<void> _openNotesSheet(Passage passage) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _NotesSheetContent(
        passage: passage,
        vaultPort: widget.vaultPort,
        onVaultChanged: widget.onVaultChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = _passages.isNotEmpty ? _passages.first.workTitle : 'Okuyucu';

    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: <Widget>[
          IconButton(
            tooltip: 'Yazıyı küçült',
            onPressed: () => widget.settingsController.adjustFontScale(-0.1),
            icon: const Icon(Icons.text_decrease),
          ),
          IconButton(
            tooltip: 'Yazıyı büyüt',
            onPressed: () => widget.settingsController.adjustFontScale(0.1),
            icon: const Icon(Icons.text_increase),
          ),
          IconButton(
            key: const Key('reader_lexicon_button'),
            tooltip: 'Lügat',
            onPressed: () => _openLexiconSheet("ye's"),
            icon: const Icon(Icons.translate),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : StreamBuilder<AudioPlaybackState>(
              stream: widget.audioPort.stateStream,
              initialData: widget.audioPort.currentState,
              builder: (context, audioSnap) {
                final playingPassageId =
                    audioSnap.data?.isPlaying == true
                        ? audioSnap.data?.activeSegment?.passageId
                        : null;

                return ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: _passages.length,
                  itemBuilder: (context, index) {
                    final passage = _passages[index];
                    final isHighlighted = passage.id == widget.initialPassageId;
                    final isPlayingNow = passage.id == playingPassageId;
                    final shaOk =
                        widget.integrityVerifier.verifyPassage(passage).isSuccess;

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Card(
                        shape: (isPlayingNow || isHighlighted)
                            ? RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                                side: BorderSide(
                                  color: isPlayingNow
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.secondary,
                                  width: 2.2,
                                ),
                              )
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                children: <Widget>[
                                  Text(
                                    '${passage.chapterPath} · ${passage.pageRef}',
                                    style:
                                        theme.textTheme.labelMedium?.copyWith(
                                      color: theme.colorScheme.primary,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    shaOk
                                        ? '[SHA-256 DOĞRULANDI]'
                                        : '[BÜTÜNLÜK HATASI]',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: shaOk
                                          ? theme.colorScheme.secondary
                                          : theme.colorScheme.error,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  if (isPlayingNow)
                                    Text(
                                      '[ŞU AN DİNLENİYOR]',
                                      style:
                                          theme.textTheme.labelSmall?.copyWith(
                                        color: theme.colorScheme.primary,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              if (shaOk)
                                SelectableText(
                                  passage.originalText,
                                  style: theme.textTheme.bodyLarge?.copyWith(
                                    height: 1.6,
                                  ),
                                )
                              else
                                const Text(
                                  'Bu pasaj SHA-256 doğrulamasından geçemediği için gösterilmiyor.',
                                ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: <Widget>[
                                  OutlinedButton.icon(
                                    key: Key('listen_${passage.id.value}'),
                                    onPressed: () => widget.audioPort
                                        .playFromPassage(passage.id),
                                    icon:
                                        const Icon(Icons.headphones, size: 18),
                                    label: const Text('Dinle'),
                                  ),
                                  OutlinedButton.icon(
                                    key: Key('bookmark_${passage.id.value}'),
                                    onPressed: () => _saveBookmark(passage),
                                    icon: const Icon(
                                      Icons.bookmark_add_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Kaydet'),
                                  ),
                                  OutlinedButton.icon(
                                    key: Key('note_${passage.id.value}'),
                                    onPressed: () => _openNotesSheet(passage),
                                    icon: const Icon(
                                      Icons.note_add_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Notlar'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: () => _showNeighbors(passage),
                                    icon:
                                        const Icon(Icons.unfold_more, size: 18),
                                    label: const Text('Önce / Sonra'),
                                  ),
                                  OutlinedButton.icon(
                                    key: Key('compare_${passage.id.value}'),
                                    onPressed: () =>
                                        _openParallelComparison(passage),
                                    icon: const Icon(
                                      Icons.compare_arrows,
                                      size: 18,
                                    ),
                                    label: const Text('Karşılaştır'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: () =>
                                        _openLexiconSheet('tevekkül'),
                                    icon: const Icon(
                                      Icons.menu_book_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Lügat'),
                                  ),
                                  OutlinedButton.icon(
                                    key: Key('report_${passage.id.value}'),
                                    onPressed: () => showZeroPiiFeedbackDialog(
                                      context: context,
                                      passage: passage,
                                      feedbackClient: widget.feedbackClient,
                                    ),
                                    icon: const Icon(
                                      Icons.flag_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Hata Bildir'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
    );
  }
}

class _LexiconSheetContent extends StatefulWidget {
  const _LexiconSheetContent({
    required this.initialTerm,
    required this.lexiconPort,
  });

  final String initialTerm;
  final LexiconLookupPort lexiconPort;

  @override
  State<_LexiconSheetContent> createState() => _LexiconSheetContentState();
}

class _LexiconSheetContentState extends State<_LexiconSheetContent> {
  late final TextEditingController _controller;
  List<LexiconEntry> _entries = const <LexiconEntry>[];

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTerm);
    _lookup(widget.initialTerm);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _lookup(String term) async {
    final res = await widget.lexiconPort.lookupTerm(term);
    if (!mounted) return;
    res.fold(
      onSuccess: (list) => setState(() => _entries = list),
      onFailure: (_) => setState(() => _entries = const <LexiconEntry>[]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'Lügat · Chatbot Açmadan Anlam',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  key: const Key('lexicon_search_input'),
                  controller: _controller,
                  decoration: const InputDecoration(
                    hintText: 'Ör. yeis, tevekkül, uhuvvet',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const Key('lexicon_search_submit'),
                onPressed: () => _lookup(_controller.text),
                child: const Text('Bak'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_entries.isEmpty)
            const Text('Bu kelime için onaylı lügat kaydı bulunamadı.')
          else
            ..._entries.map(
              (entry) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '${entry.headword}${entry.ottomanScript != null ? ' (${entry.ottomanScript})' : ''}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      if (entry.rootOrigin != null)
                        Text('Köken: ${entry.rootOrigin}'),
                      const SizedBox(height: 4),
                      Text(entry.shortGloss),
                      if (entry.contextualNote != null) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          'Bağlam: ${entry.contextualNote}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _NotesSheetContent extends StatefulWidget {
  const _NotesSheetContent({
    required this.passage,
    required this.vaultPort,
    this.onVaultChanged,
  });

  final Passage passage;
  final PersonalVaultPort vaultPort;
  final VoidCallback? onVaultChanged;

  @override
  State<_NotesSheetContent> createState() => _NotesSheetContentState();
}

class _NotesSheetContentState extends State<_NotesSheetContent> {
  final TextEditingController _controller = TextEditingController();
  List<UserNote> _notes = const <UserNote>[];

  @override
  void initState() {
    super.initState();
    _loadNotes();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadNotes() async {
    final res = await widget.vaultPort.listNotesForPassage(widget.passage.id);
    if (!mounted) return;
    res.fold(
      onSuccess: (items) => setState(() => _notes = items),
      onFailure: (_) {},
    );
  }

  Future<void> _saveNote() async {
    final body = _controller.text.trim();
    if (body.isEmpty) return;
    final now = DateTime.now().toUtc();
    await widget.vaultPort.saveNote(
      UserNote(
        noteId: 'note-${now.microsecondsSinceEpoch}',
        passageId: widget.passage.id,
        editionId: widget.passage.editionId,
        body: body,
        updatedAtUtc: now,
      ),
    );
    widget.onVaultChanged?.call();
    _controller.clear();
    await _loadNotes();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'Kişisel Notlar (Yalnız Cihaz İçi · user_vault.db)',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('reader_note_input'),
            controller: _controller,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              hintText: 'Bu pasajla ilgili kişisel notunuzu yazın...',
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const Key('reader_note_save_button'),
            onPressed: _saveNote,
            child: const Text('Notu Kaydet'),
          ),
          const SizedBox(height: 12),
          if (_notes.isEmpty)
            const Text('Bu pasaj için henüz not eklenmedi.')
          else
            ..._notes.map(
              (n) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text(n.body),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
