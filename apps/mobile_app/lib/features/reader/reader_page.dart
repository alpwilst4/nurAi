import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:vault_domain/vault_domain.dart';

import '../../services/edge_worker_http_clients.dart';
import '../../services/passage_plain_turkish_explainer.dart';
import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';
import '../common/bookmark_toggle_button.dart';
import '../common/plain_turkish_explanation_box.dart';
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
    this.initialLangCode = 'tr',
    this.explainer,
    this.isLocalAiReady = false,
    this.feedbackClient,
    this.vaultRevision,
    this.onVaultChanged,
  });

  final String workId;
  final PassageId? initialPassageId;
  final String initialLangCode;
  final CorpusReadPort corpusReadPort;
  final LexiconLookupPort lexiconPort;
  final PassageAlignmentPort alignmentPort;
  final PersonalVaultPort vaultPort;
  final AudioPlaybackPort audioPort;
  final CitationIntegrityVerifier integrityVerifier;
  final ReadingSettingsController settingsController;
  final PassagePlainTurkishExplainer? explainer;
  final bool isLocalAiReady;
  final ZeroPiiFeedbackClientPort? feedbackClient;
  final ValueListenable<int>? vaultRevision;
  final VoidCallback? onVaultChanged;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  final ScrollController _scrollController = ScrollController();

  List<Passage> _passages = const <Passage>[];
  List<String> _availableLanguages = const <String>['tr'];
  late String _activeLang;
  int _startIndex = 0;
  bool _loading = true;

  final Set<String> _expandedExplanations = <String>{};
  final Set<String> _loadingExplanations = <String>{};
  final Map<String, PlainTurkishExplanation> _explanations =
      <String, PlainTurkishExplanation>{};
  Map<String, String> _bookmarkIdByPassageId = <String, String>{};
  Map<String, String> _savedBookIdByKey = <String, String>{};

  @override
  void initState() {
    super.initState();
    _activeLang = widget.initialLangCode.toLowerCase();
    widget.vaultRevision?.addListener(_loadBookmarkState);
    _loadWorkData(targetPassageId: widget.initialPassageId);
    _loadBookmarkState();
  }

  @override
  void didUpdateWidget(covariant ReaderPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vaultRevision != widget.vaultRevision) {
      oldWidget.vaultRevision?.removeListener(_loadBookmarkState);
      widget.vaultRevision?.addListener(_loadBookmarkState);
    }
  }

  @override
  void dispose() {
    widget.vaultRevision?.removeListener(_loadBookmarkState);
    _scrollController.dispose();
    super.dispose();
  }

  static String _bookKey(String workId, String langCode) =>
      '$workId|${langCode.toLowerCase()}';

  Future<void> _loadBookmarkState() async {
    final results = await Future.wait<Object>(<Future<Object>>[
      widget.vaultPort.listBookmarks(),
      widget.vaultPort.listSavedBooks(),
    ]);
    if (!mounted) return;
    final bmRes = results[0] as Result<List<UserBookmark>, DomainFailure>;
    final bookRes = results[1] as Result<List<SavedBook>, DomainFailure>;
    final nextPassages = <String, String>{};
    if (bmRes case Success<List<UserBookmark>, DomainFailure>(:final value)) {
      for (final bm in value) {
        nextPassages[bm.passageId.value] = bm.bookmarkId;
      }
    }
    final nextBooks = <String, String>{};
    if (bookRes case Success<List<SavedBook>, DomainFailure>(:final value)) {
      for (final b in value) {
        nextBooks[_bookKey(b.workId, b.langCode)] = b.bookBookmarkId;
      }
    }
    setState(() {
      _bookmarkIdByPassageId = nextPassages;
      _savedBookIdByKey = nextBooks;
    });
  }

  Future<void> _loadWorkData({
    String? langOverride,
    PassageId? targetPassageId,
  }) async {
    setState(() => _loading = true);
    final langsRes =
        await widget.corpusReadPort.listAvailableLanguagesForWork(widget.workId);
    final available = langsRes.fold(
      onSuccess: (list) => list.isEmpty ? const <String>['tr'] : list,
      onFailure: (_) => const <String>['tr'],
    );

    var desiredLang = (langOverride ?? _activeLang).toLowerCase();
    if (!available.contains(desiredLang)) {
      desiredLang = available.first;
    }

    final res = await widget.corpusReadPort.listPassagesForWork(
      widget.workId,
      langCode: desiredLang,
    );
    if (!mounted) return;

    res.fold(
      onSuccess: (items) {
        var resolvedStart = 0;
        if (targetPassageId != null) {
          final idx = items.indexWhere((p) => p.id == targetPassageId);
          if (idx > 0) resolvedStart = idx;
        }
        setState(() {
          _availableLanguages = available;
          _activeLang = desiredLang;
          _passages = items;
          _startIndex = resolvedStart;
          _loading = false;
        });

        if (items.isNotEmpty) {
          final focused = items[resolvedStart];
          widget.settingsController.recordLastRead(
            LastReadPosition(
              workId: widget.workId,
              workTitle: focused.workTitle,
              langCode: desiredLang,
              passageId: focused.id,
              chapterPath: focused.chapterPath,
            ),
          );
        }
      },
      onFailure: (_) => setState(() {
        _availableLanguages = available;
        _activeLang = desiredLang;
        _loading = false;
      }),
    );
  }

  Future<void> _togglePlainTurkish(Passage passage) async {
    final key = passage.id.value;
    if (_expandedExplanations.contains(key)) {
      setState(() => _expandedExplanations.remove(key));
      return;
    }

    setState(() => _expandedExplanations.add(key));
    if (_explanations.containsKey(key)) return;

    final explainer = widget.explainer;
    if (explainer == null) return;

    setState(() => _loadingExplanations.add(key));
    final result = await explainer.explainPassage(
      passage,
      useLocalAi: widget.isLocalAiReady,
    );
    if (!mounted) return;
    setState(() {
      _loadingExplanations.remove(key);
      _explanations[key] = result;
    });
  }

  Future<void> _refreshPlainTurkish(Passage passage) async {
    final key = passage.id.value;
    final explainer = widget.explainer;
    if (explainer == null) return;

    setState(() => _loadingExplanations.add(key));
    final result = await explainer.explainPassage(
      passage,
      useLocalAi: widget.isLocalAiReady,
      forceRefresh: true,
    );
    if (!mounted) return;
    setState(() {
      _loadingExplanations.remove(key);
      _explanations[key] = result;
    });
  }

  void _jumpToIndex(int index) {
    setState(() => _startIndex = index.clamp(0, _passages.length - 1));
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (_passages.isNotEmpty) {
      final p = _passages[_startIndex];
      widget.settingsController.recordLastRead(
        LastReadPosition(
          workId: widget.workId,
          workTitle: p.workTitle,
          langCode: _activeLang,
          passageId: p.id,
          chapterPath: p.chapterPath,
        ),
      );
    }
  }

  Future<void> _openTableOfContents() async {
    if (_passages.isEmpty) return;
    final chapters = <({String title, int index})>[];
    String? lastChapter;
    for (var i = 0; i < _passages.length; i++) {
      final ch = _passages[i].chapterPath;
      if (ch != lastChapter) {
        chapters.add((title: ch, index: i));
        lastChapter = ch;
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        maxChildSize: 0.9,
        minChildSize: 0.4,
        builder: (ctx, scrollCtrl) => Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'İçindekiler (${chapters.length} bölüm)',
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.separated(
                controller: scrollCtrl,
                itemCount: chapters.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (ctx, idx) {
                  final item = chapters[idx];
                  final isCurrent = item.index == _startIndex;
                  return ListTile(
                    selected: isCurrent,
                    title: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Text(
                      '#${item.index + 1}',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _jumpToIndex(item.index);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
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
      isScrollControlled: true,
      builder: (ctx) {
        final sheetLayout = AppResponsive.of(ctx);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: sheetLayout.modalMaxHeight(),
            ),
            child: ListView(
              shrinkWrap: true,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.all(sheetLayout.cardPadding),
              children: <Widget>[
                Text(
                  'Önce ve Sonra Bağlamı',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 12),
                ...neighbors.map(
                  (n) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Card(
                      child: Padding(
                        padding: EdgeInsets.all(sheetLayout.isExtraCompact ? 12 : 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '${n.id == passage.id ? "Seçili Bölüm · " : ""}${n.chapterPath}',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: Theme.of(ctx).colorScheme.primary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(n.originalText, style: const TextStyle(height: 1.6)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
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
      builder: (ctx) {
        final sheetLayout = AppResponsive.of(ctx);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: sheetLayout.modalMaxHeight(),
            ),
            child: Padding(
              padding: EdgeInsets.all(sheetLayout.cardPadding),
              child: LayoutBuilder(
                builder: (ctx, constraints) {
                  final isWide = constraints.maxWidth >= 600;
                  final sourceCard = Card(
                    child: Padding(
                      padding: EdgeInsets.all(sheetLayout.isExtraCompact ? 12 : 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Özgün Türkçe · ${passage.chapterPath}',
                            style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(ctx).colorScheme.primary,
                                ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            passage.originalText,
                            style: const TextStyle(height: 1.6),
                          ),
                        ],
                      ),
                    ),
                  );

                  final translationWidgets = alignments.isEmpty
                      ? <Widget>[
                          const Card(
                            child: Padding(
                              padding: EdgeInsets.all(14),
                              child: Text(
                                'Bu bölüm için eşleştirilmiş paralel çeviri bulunmuyor.',
                              ),
                            ),
                          ),
                        ]
                      : alignments
                          .map(
                            (aln) => Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Card(
                                child: Padding(
                                  padding: EdgeInsets.all(
                                    sheetLayout.isExtraCompact ? 12 : 14,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        '${_langFullName(aln.targetLangCode)} Çevirisi',
                                        style: Theme.of(ctx)
                                            .textTheme
                                            .labelMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                              color: Theme.of(ctx)
                                                  .colorScheme
                                                  .secondary,
                                            ),
                                      ),
                                      const SizedBox(height: 8),
                                      Directionality(
                                        textDirection: aln.isRtl
                                            ? TextDirection.rtl
                                            : TextDirection.ltr,
                                        child: Text(
                                          aln.targetText,
                                          textAlign: aln.isRtl
                                              ? TextAlign.right
                                              : TextAlign.left,
                                          style: TextStyle(
                                            height: aln.isRtl ? 1.85 : 1.6,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          )
                          .toList(growable: false);

                  return SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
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
                        const SizedBox(height: 12),
                        if (isWide)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Expanded(child: sourceCard),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: translationWidgets,
                                ),
                              ),
                            ],
                          )
                        else ...<Widget>[
                          sourceCard,
                          const SizedBox(height: 10),
                          ...translationWidgets,
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _togglePassageBookmark(Passage passage) async {
    final key = passage.id.value;
    final existingId = _bookmarkIdByPassageId[key];
    if (existingId != null) {
      final res = await widget.vaultPort.deleteBookmark(existingId);
      if (res.isFailure) return;
      if (mounted) {
        setState(() {
          _bookmarkIdByPassageId = Map<String, String>.from(_bookmarkIdByPassageId)
            ..remove(key);
        });
      }
      widget.onVaultChanged?.call();
      _showSnack('Kaydedilenlerden kaldırıldı.');
      return;
    }

    final bookmark = UserBookmark(
      bookmarkId: 'bm-${passage.id.value}',
      passageId: passage.id,
      editionId: passage.editionId,
      createdAtUtc: DateTime.now().toUtc(),
      label: '${passage.workTitle} · ${passage.chapterPath}',
    );
    final res = await widget.vaultPort.saveBookmark(bookmark);
    if (res.isFailure) return;
    if (mounted) {
      setState(() {
        _bookmarkIdByPassageId = Map<String, String>.from(_bookmarkIdByPassageId)
          ..[key] = bookmark.bookmarkId;
      });
    }
    widget.onVaultChanged?.call();
    _showSnack('Kaydedilenlere eklendi.');
  }

  Future<void> _toggleBookBookmark() async {
    if (_passages.isEmpty) return;
    final key = _bookKey(widget.workId, _activeLang);
    final existingId = _savedBookIdByKey[key];
    if (existingId != null) {
      final res = await widget.vaultPort.deleteSavedBook(existingId);
      if (res.isFailure) return;
      if (mounted) {
        setState(() {
          _savedBookIdByKey = Map<String, String>.from(_savedBookIdByKey)
            ..remove(key);
        });
      }
      widget.onVaultChanged?.call();
      _showSnack('Kitap kaydedilenlerden kaldırıldı.');
      return;
    }

    final first = _passages.first;
    final book = SavedBook(
      bookBookmarkId: 'book-${widget.workId}-$_activeLang',
      workId: widget.workId,
      langCode: _activeLang,
      workTitle: first.workTitle,
      editionId: first.editionId,
      createdAtUtc: DateTime.now().toUtc(),
    );
    final res = await widget.vaultPort.saveBook(book);
    if (res.isFailure) return;
    if (mounted) {
      setState(() {
        _savedBookIdByKey = Map<String, String>.from(_savedBookIdByKey)
          ..[key] = book.bookBookmarkId;
      });
    }
    widget.onVaultChanged?.call();
    _showSnack('Kitap kaydedilenlere eklendi.');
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
    final layout = AppResponsive.of(context);
    final title = _passages.isNotEmpty ? _passages.first.workTitle : 'Okuyucu';
    final isRtl = _activeLang == 'ar';
    final visibleCount = _passages.length - _startIndex;
    final showInlineFontButtons = layout.size.width >= 430;
    final compactActionDensity =
        layout.isCompact ? VisualDensity.compact : VisualDensity.standard;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: layout.isExtraCompact ? 4 : null,
        title: Text(
          title,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          if (_availableLanguages.length > 1)
            PopupMenuButton<String>(
              key: const Key('reader_lang_button'),
              tooltip: 'Dil Değiştir',
              initialValue: _activeLang,
              onSelected: (lang) {
                widget.settingsController.setSelectedLangCode(lang);
                _loadWorkData(langOverride: lang);
              },
              itemBuilder: (ctx) => _availableLanguages
                  .map(
                    (code) => PopupMenuItem<String>(
                      value: code,
                      child: Row(
                        children: <Widget>[
                          if (code == _activeLang)
                            Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: theme.colorScheme.primary,
                            )
                          else
                            const SizedBox(width: 18),
                          const SizedBox(width: 8),
                          Text(_langFullName(code)),
                        ],
                      ),
                    ),
                  )
                  .toList(growable: false),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: layout.isExtraCompact ? 4 : 6,
                  vertical: 6,
                ),
                child: Chip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  label: Text(
                    _activeLang.toUpperCase(),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          BookmarkToggleButton(
            key: const Key('reader_bookmark_book_button'),
            isSaved:
                _savedBookIdByKey.containsKey(_bookKey(widget.workId, _activeLang)),
            onPressed: _passages.isEmpty ? null : _toggleBookBookmark,
            unsavedTooltip: 'Kitabı Kaydet',
            savedTooltip: 'Kitabı Kayıttan Kaldır',
            visualDensity: compactActionDensity,
            constraints: layout.isExtraCompact
                ? const BoxConstraints(minWidth: 34, minHeight: 34)
                : null,
            padding: layout.isExtraCompact ? EdgeInsets.zero : null,
          ),
          IconButton(
            key: const Key('reader_toc_button'),
            tooltip: 'İçindekiler',
            visualDensity: compactActionDensity,
            onPressed: _passages.isEmpty ? null : _openTableOfContents,
            icon: const Icon(Icons.format_list_bulleted_rounded),
          ),
          if (showInlineFontButtons) ...<Widget>[
            IconButton(
              tooltip: 'Yazıyı küçült',
              visualDensity: compactActionDensity,
              onPressed: () => widget.settingsController.adjustFontScale(-0.1),
              icon: const Icon(Icons.text_decrease_rounded),
            ),
            IconButton(
              tooltip: 'Yazıyı büyüt',
              visualDensity: compactActionDensity,
              onPressed: () => widget.settingsController.adjustFontScale(0.1),
              icon: const Icon(Icons.text_increase_rounded),
            ),
          ],
          IconButton(
            key: const Key('reader_lexicon_button'),
            tooltip: 'Lügat',
            visualDensity: compactActionDensity,
            onPressed: () => _openLexiconSheet("ye's"),
            icon: const Icon(Icons.menu_book_outlined),
          ),
          if (!showInlineFontButtons)
            PopupMenuButton<String>(
              tooltip: 'Yazı Boyutu',
              icon: const Icon(Icons.text_fields_rounded),
              onSelected: (action) {
                if (action == 'decrease') {
                  widget.settingsController.adjustFontScale(-0.1);
                } else if (action == 'increase') {
                  widget.settingsController.adjustFontScale(0.1);
                }
              },
              itemBuilder: (ctx) => const <PopupMenuEntry<String>>[
                PopupMenuItem<String>(
                  value: 'decrease',
                  child: Text('Yazıyı Küçült (A-)'),
                ),
                PopupMenuItem<String>(
                  value: 'increase',
                  child: Text('Yazıyı Büyüt (A+)'),
                ),
              ],
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _passages.isEmpty
              ? const Center(child: Text('Bu dilde görüntülenecek bölüm bulunamadı.'))
              : StreamBuilder<AudioPlaybackState>(
                  stream: widget.audioPort.stateStream,
                  initialData: widget.audioPort.currentState,
                  builder: (context, audioSnap) {
                    final playingPassageId =
                        audioSnap.data?.isPlaying == true
                            ? audioSnap.data?.activeSegment?.passageId
                            : null;

                    return CalmContentFrame(
                      maxWidth: 780,
                      child: ListView.builder(
                        controller: _scrollController,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: EdgeInsets.fromLTRB(
                          layout.horizontalPadding,
                          12,
                          layout.horizontalPadding,
                          36,
                        ),
                        itemCount: visibleCount + (_startIndex > 0 ? 1 : 0),
                        itemBuilder: (context, rawIdx) {
                          if (_startIndex > 0 && rawIdx == 0) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 14),
                              child: OutlinedButton.icon(
                                onPressed: () => _jumpToIndex(0),
                                icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                                label: Text(
                                  'Kitabın başına dön ($_startIndex önceki bölüm)',
                                ),
                              ),
                            );
                          }
                          final index =
                              _startIndex + (_startIndex > 0 ? rawIdx - 1 : rawIdx);
                          final passage = _passages[index];
                          final isHighlighted =
                              passage.id == widget.initialPassageId;
                          final isPlayingNow = passage.id == playingPassageId;
                          final shaOk = widget.integrityVerifier
                              .verifyPassage(passage)
                              .isSuccess;
                          final isExplainOpen =
                              _expandedExplanations.contains(passage.id.value);
                          final isExplainLoading =
                              _loadingExplanations.contains(passage.id.value);

                          return Padding(
                            padding: const EdgeInsets.only(bottom: 18),
                            child: Card(
                              shape: (isPlayingNow || isHighlighted)
                                  ? RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(16),
                                      side: BorderSide(
                                        color: isPlayingNow
                                            ? theme.colorScheme.primary
                                            : theme.colorScheme.secondary,
                                        width: 2,
                                      ),
                                    )
                                  : null,
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  layout.cardPadding,
                                  layout.cardPadding,
                                  layout.cardPadding,
                                  10,
                                ),
                                child: Column(
                                  crossAxisAlignment: isRtl
                                      ? CrossAxisAlignment.end
                                      : CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Row(
                                      children: <Widget>[
                                        Expanded(
                                          child: Text(
                                            passage.chapterPath,
                                            style: theme.textTheme.titleSmall
                                                ?.copyWith(
                                              color: theme.colorScheme.primary,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                        if (isPlayingNow)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: theme
                                                  .colorScheme.primaryContainer,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Text(
                                              'Dinleniyor',
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                color:
                                                    theme.colorScheme.primary,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    if (shaOk)
                                      Directionality(
                                        textDirection: isRtl
                                            ? TextDirection.rtl
                                            : TextDirection.ltr,
                                        child: SelectableText(
                                          passage.originalText,
                                          textAlign: isRtl
                                              ? TextAlign.right
                                              : TextAlign.left,
                                          style: theme.textTheme.bodyLarge
                                              ?.copyWith(
                                            height: isRtl ? 1.9 : 1.72,
                                          ),
                                        ),
                                      )
                                    else
                                      Text(
                                        'Bu bölüm bütünlük doğrulamasından geçemediği için gösterilmiyor.',
                                        style: TextStyle(
                                          color: theme.colorScheme.error,
                                        ),
                                      ),
                                    if (isExplainOpen) ...<Widget>[
                                      const SizedBox(height: 14),
                                      PlainTurkishExplanationBox(
                                        explanation:
                                            _explanations[passage.id.value],
                                        loading: isExplainLoading,
                                        showEmptyHint: true,
                                        onRefresh: widget.isLocalAiReady
                                            ? () => _refreshPlainTurkish(passage)
                                            : null,
                                      ),
                                    ],
                                    const SizedBox(height: 12),
                                    Divider(
                                      height: 1,
                                      color: theme.colorScheme.outlineVariant
                                          .withValues(alpha: 0.6),
                                    ),
                                    const SizedBox(height: 4),
                                    // Responsive calm action bar (never overflows on compact phones)
                                    SizedBox(
                                      width: double.infinity,
                                      child: Wrap(
                                        alignment: WrapAlignment.spaceBetween,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        spacing: 4,
                                        runSpacing: 2,
                                        children: <Widget>[
                                          if (_activeLang == 'tr')
                                            TextButton.icon(
                                              key: Key(
                                                'explain_${passage.id.value}',
                                              ),
                                              style: TextButton.styleFrom(
                                                visualDensity:
                                                    VisualDensity.compact,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 4,
                                                ),
                                              ),
                                              onPressed: () =>
                                                  _togglePlainTurkish(passage),
                                              icon: Icon(
                                                isExplainOpen
                                                    ? Icons.expand_less_rounded
                                                    : Icons.translate_rounded,
                                                size: 18,
                                              ),
                                              label: Text(
                                                isExplainOpen
                                                    ? 'Açıklamayı Gizle'
                                                    : 'Anlaşılır Türkçe',
                                              ),
                                            ),
                                          Wrap(
                                            spacing: 0,
                                            runSpacing: 0,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: <Widget>[
                                              IconButton(
                                                key: Key(
                                                  'listen_${passage.id.value}',
                                                ),
                                                visualDensity:
                                                    compactActionDensity,
                                                tooltip: 'Dinle',
                                                onPressed: () => widget
                                                    .audioPort
                                                    .playFromPassage(
                                                  passage.id,
                                                ),
                                                icon: const Icon(
                                                  Icons.headphones_outlined,
                                                  size: 20,
                                                ),
                                              ),
                                              BookmarkToggleButton(
                                                key: Key(
                                                  'bookmark_${passage.id.value}',
                                                ),
                                                isSaved: _bookmarkIdByPassageId
                                                    .containsKey(
                                                  passage.id.value,
                                                ),
                                                visualDensity:
                                                    compactActionDensity,
                                                onPressed: () =>
                                                    _togglePassageBookmark(
                                                  passage,
                                                ),
                                              ),
                                              IconButton(
                                                key: Key(
                                                  'note_${passage.id.value}',
                                                ),
                                                visualDensity:
                                                    compactActionDensity,
                                                tooltip: 'Notlar',
                                                onPressed: () =>
                                                    _openNotesSheet(passage),
                                                icon: const Icon(
                                                  Icons.edit_note_rounded,
                                                  size: 20,
                                                ),
                                              ),
                                              IconButton(
                                                key: Key(
                                                  'compare_${passage.id.value}',
                                                ),
                                                visualDensity:
                                                    compactActionDensity,
                                                tooltip: 'Dilleri Karşılaştır',
                                                onPressed: () =>
                                                    _openParallelComparison(
                                                  passage,
                                                ),
                                                icon: const Icon(
                                                  Icons.compare_arrows_rounded,
                                                  size: 20,
                                                ),
                                              ),
                                              PopupMenuButton<String>(
                                                key: Key(
                                                  'more_${passage.id.value}',
                                                ),
                                                tooltip: 'Diğer',
                                                icon: const Icon(
                                                  Icons.more_horiz_rounded,
                                                  size: 20,
                                                ),
                                                onSelected: (action) {
                                                  switch (action) {
                                                    case 'neighbors':
                                                      _showNeighbors(passage);
                                                    case 'lexicon':
                                                      _openLexiconSheet(
                                                        'tevekkül',
                                                      );
                                                    case 'report':
                                                      showZeroPiiFeedbackDialog(
                                                        context: context,
                                                        passage: passage,
                                                        feedbackClient: widget
                                                            .feedbackClient,
                                                      );
                                                  }
                                                },
                                                itemBuilder: (ctx) =>
                                                    <PopupMenuEntry<String>>[
                                                  const PopupMenuItem<String>(
                                                    value: 'neighbors',
                                                    child: Text(
                                                      'Önce / Sonra Bağlamı',
                                                    ),
                                                  ),
                                                  const PopupMenuItem<String>(
                                                    value: 'lexicon',
                                                    child: Text('Lügatte Ara'),
                                                  ),
                                                  PopupMenuItem<String>(
                                                    key: Key(
                                                      'report_${passage.id.value}',
                                                    ),
                                                    value: 'report',
                                                    child: const Text(
                                                      'Hata Bildir',
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
    );
  }

  static String _langFullName(String code) {
    return switch (code.toLowerCase()) {
      'ar' => 'العربية (Arapça)',
      'en' => 'English (İngilizce)',
      _ => 'Türkçe',
    };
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
  final Object _lexiconTapRegionGroupId = Object();
  List<LexiconEntry> _entries = const <LexiconEntry>[];

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTerm);
    _lookup(widget.initialTerm, dismissKeyboard: false);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _lookup(String term, {bool dismissKeyboard = true}) async {
    if (dismissKeyboard) {
      AppResponsive.dismissKeyboard();
    }
    final res = await widget.lexiconPort.lookupTerm(term);
    if (!mounted) return;
    res.fold(
      onSuccess: (list) => setState(() => _entries = list),
      onFailure: (_) => setState(() => _entries = const <LexiconEntry>[]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = AppResponsive.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: layout.modalMaxHeight()),
        child: KeyboardDismissScope(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(
              layout.cardPadding,
              layout.cardPadding,
              layout.cardPadding,
              layout.cardPadding + layout.viewInsets.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Risale-i Nur Lügatı',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 12),
                TapRegion(
                  groupId: _lexiconTapRegionGroupId,
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          key: const Key('lexicon_search_input'),
                          controller: _controller,
                          groupId: _lexiconTapRegionGroupId,
                          autofocus: false,
                          textInputAction: TextInputAction.search,
                          onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                          onSubmitted: _lookup,
                          decoration: const InputDecoration(
                            hintText: 'Ör. yeis, tevekkül, uhuvvet',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const Key('lexicon_search_submit'),
                        style: layout.isExtraCompact
                            ? FilledButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 14),
                              )
                            : null,
                        onPressed: () => _lookup(_controller.text),
                        child: const Text('Bak'),
                      ),
                    ],
                  ),
                ),
          const SizedBox(height: 14),
          if (_entries.isEmpty)
            const Text('Bu kelime için lügat kaydı bulunamadı.')
          else
            ..._entries.map(
              (entry) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '${entry.headword}${entry.ottomanScript != null ? '  (${entry.ottomanScript})' : ''}',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        if (entry.rootOrigin != null)
                          Text(
                            'Köken: ${entry.rootOrigin}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        const SizedBox(height: 4),
                        Text(entry.shortGloss),
                        if (entry.contextualNote != null) ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            entry.contextualNote!,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
          ),
        ),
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
  final Object _noteTapRegionGroupId = Object();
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
    AppResponsive.dismissKeyboard();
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
    final layout = AppResponsive.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: layout.modalMaxHeight()),
        child: KeyboardDismissScope(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(
              layout.cardPadding,
              layout.cardPadding,
              layout.cardPadding,
              layout.cardPadding + layout.viewInsets.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Kişisel Notlar',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 10),
                TapRegion(
                  groupId: _noteTapRegionGroupId,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      TextField(
                        key: const Key('reader_note_input'),
                        controller: _controller,
                        groupId: _noteTapRegionGroupId,
                        autofocus: false,
                        minLines: 2,
                        maxLines: 4,
                        onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                        decoration: const InputDecoration(
                          hintText: 'Bu bölümle ilgili kişisel notunuzu yazın...',
                        ),
                      ),
                      const SizedBox(height: 10),
                      FilledButton(
                        key: const Key('reader_note_save_button'),
                        onPressed: _saveNote,
                        child: const Text('Notu Kaydet'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                if (_notes.isEmpty)
                  const Text('Bu bölüm için henüz not eklenmedi.')
                else
                  ..._notes.map(
                    (n) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(n.body),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
