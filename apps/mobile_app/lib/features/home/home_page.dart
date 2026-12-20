import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';
import '../learning/widgets/home_streak_card.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.corpusReadPort,
    required this.hybridSearchPort,
    required this.audioPort,
    required this.settingsController,
    required this.onOpenReader,
    required this.onOpenGuidanceTab,
    required this.onOpenLibraryTab,
    required this.onOpenLearningTab,
    required this.onOpenSettings,
  });

  final CorpusReadPort corpusReadPort;
  final HybridSearchPort hybridSearchPort;
  final AudioPlaybackPort audioPort;
  final ReadingSettingsController settingsController;
  final void Function({
    required String workId,
    PassageId? initialPassageId,
    String? langCode,
  }) onOpenReader;
  final void Function({String? initialPrompt}) onOpenGuidanceTab;
  final VoidCallback onOpenLibraryTab;
  final VoidCallback onOpenLearningTab;
  final VoidCallback onOpenSettings;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _searchController = TextEditingController();
  final Object _searchTapRegionGroupId = Object();
  List<WorkSummary> _works = const <WorkSummary>[];
  List<VerifiedCitation> _searchHits = const <VerifiedCitation>[];
  bool _loadingWorks = true;
  bool _hasSearched = false;
  bool _searching = false;
  String _loadedLang = 'tr';

  static const List<({String label, String prompt, IconData icon})>
      _quickPrompts = <({String label, String prompt, IconData icon})>[
    (
      label: 'Sabır ve Hastalık',
      prompt:
          'Uzun süredir devam eden hastalığım yüzünden sabrım tükeniyor, nasıl bakmalıyım?',
      icon: Icons.healing_outlined,
    ),
    (
      label: 'Geçim ve Tevekkül',
      prompt:
          'Geçim sıkıntısı ve gelecek kaygısı yüzünden içim daralıyor, tevekkül nasıl anlaşılır?',
      icon: Icons.spa_outlined,
    ),
    (
      label: 'Kırgınlık ve Kardeşlik',
      prompt:
          'Bir yakınım bana haksızlık etti, içimdeki öfke ve kırgınlığı nasıl aşabilirim?',
      icon: Icons.favorite_outline,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _loadedLang = widget.settingsController.value.selectedLangCode;
    widget.settingsController.addListener(_onSettingsChanged);
    _loadWorks();
  }

  @override
  void dispose() {
    widget.settingsController.removeListener(_onSettingsChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onSettingsChanged() {
    final nextLang = widget.settingsController.value.selectedLangCode;
    if (nextLang != _loadedLang) {
      _loadedLang = nextLang;
      _loadWorks();
      if (_hasSearched) _runQuickSearch();
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadWorks() async {
    final lang = widget.settingsController.value.selectedLangCode;
    var res = await widget.corpusReadPort.listWorks(langCode: lang);
    if (!mounted) return;
    var list = res.fold(
      onSuccess: (works) => works,
      onFailure: (_) => const <WorkSummary>[],
    );
    if (list.isEmpty && lang != 'tr') {
      res = await widget.corpusReadPort.listWorks(langCode: 'tr');
      if (!mounted) return;
      list = res.fold(
        onSuccess: (works) => works,
        onFailure: (_) => const <WorkSummary>[],
      );
    }
    setState(() {
      _works = list;
      _loadingWorks = false;
    });
  }

  WorkSummary? _resolveFeaturedWork() {
    if (_works.isEmpty) return null;
    final last = widget.settingsController.value.lastRead;
    if (last != null) {
      for (final w in _works) {
        if (w.workId == last.workId) return w;
      }
    }
    for (final w in _works) {
      if (w.workId == 'WORK-SOZLER') return w;
    }
    return _works.first;
  }

  Future<void> _runQuickSearch() async {
    AppResponsive.dismissKeyboard();
    final q = _searchController.text.trim();
    if (q.isEmpty) {
      setState(() {
        _searchHits = const <VerifiedCitation>[];
        _hasSearched = false;
      });
      return;
    }
    setState(() => _searching = true);
    final res = await widget.hybridSearchPort.searchPassages(
      query: q,
      themeCodes: const <String>[],
      limit: 6,
      langCode: widget.settingsController.value.selectedLangCode,
    );
    if (!mounted) return;
    res.fold(
      onSuccess: (hits) {
        setState(() {
          _searchHits = hits;
          _hasSearched = true;
          _searching = false;
        });
      },
      onFailure: (_) {
        setState(() {
          _searchHits = const <VerifiedCitation>[];
          _hasSearched = true;
          _searching = false;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final settings = widget.settingsController.value;
    final featuredWork = _resolveFeaturedWork();
    final lastRead = settings.lastRead;
    final isContinuing = lastRead != null &&
        featuredWork != null &&
        lastRead.workId == featuredWork.workId;

    return CalmContentFrame(
      child: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: layout.pagePadding,
        children: <Widget>[
          // Clean, minimal header
          Row(
            children: <Widget>[
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.auto_stories_rounded,
                  color: theme.colorScheme.primary,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Risale-i Nur AI',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                      ),
                    ),
                    Text(
                      'Çevrimdışı Kütüphane ve Rehber',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton.filledTonal(
                key: const Key('home_settings_button'),
                tooltip: 'Ayarlar',
                onPressed: widget.onOpenSettings,
                icon: const Icon(Icons.tune_rounded),
              ),
            ],
          ),
          const SizedBox(height: 22),

          // 1. Primary Reading Card (Continue Reading / Featured Work)
          Card(
            child: Padding(
              padding: EdgeInsets.all(layout.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.bookmark_outline_rounded,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          isContinuing ? 'KALDIĞIN YERDEN DEVAM ET' : 'OKUMAYA BAŞLA',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.9,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (_loadingWorks)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: LinearProgressIndicator(),
                    )
                  else if (featuredWork != null) ...<Widget>[
                    Text(
                      featuredWork.canonicalTitle,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isContinuing && lastRead.chapterPath != null
                          ? lastRead.chapterPath!
                          : '${featuredWork.passageCount} bölüm · ${_langDisplayName(featuredWork.langCode)}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 18),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: <Widget>[
                        FilledButton.icon(
                          key: const Key('home_read_now_button'),
                          onPressed: () => widget.onOpenReader(
                            workId: featuredWork.workId,
                            initialPassageId:
                                isContinuing ? lastRead.passageId : null,
                            langCode: featuredWork.langCode,
                          ),
                          icon: const Icon(Icons.menu_book_rounded, size: 19),
                          label: Text(
                            isContinuing ? 'Okumaya Devam Et' : 'Okumaya Başla',
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('home_listen_now_button'),
                          onPressed: () async {
                            final pRes = await widget.corpusReadPort
                                .listPassagesForWork(
                              featuredWork.workId,
                              langCode: featuredWork.langCode,
                            );
                            pRes.fold(
                              onSuccess: (passages) {
                                if (passages.isNotEmpty) {
                                  widget.audioPort
                                      .playFromPassage(passages.first.id);
                                }
                              },
                              onFailure: (_) {},
                            );
                          },
                          icon: const Icon(Icons.headphones_rounded, size: 19),
                          label: const Text('Dinle'),
                        ),
                        TextButton.icon(
                          onPressed: widget.onOpenLibraryTab,
                          icon: const Icon(Icons.library_books_outlined, size: 18),
                          label: Text('Tüm Kitaplar (${_works.length})'),
                        ),
                      ],
                    ),
                  ] else
                    const Text('Yüklü kitap paketi bulunamadı.'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // 2. Quick Search Card
          Card(
            child: Padding(
              padding: EdgeInsets.all(layout.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Külliyatta Ara',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TapRegion(
                    groupId: _searchTapRegionGroupId,
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            key: const Key('home_quick_search_field'),
                            controller: _searchController,
                            groupId: _searchTapRegionGroupId,
                            autofocus: false,
                            textInputAction: TextInputAction.search,
                            onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                            onSubmitted: (_) => _runQuickSearch(),
                            decoration: InputDecoration(
                              hintText: layout.isExtraCompact
                                  ? 'Kavram veya kelime ara...'
                                  : 'Kavram veya kelime ara (ör. tevekkül, sabır, yeis)',
                              prefixIcon: const Icon(Icons.search_rounded),
                              suffixIcon: _searchController.text.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.close, size: 18),
                                      onPressed: () {
                                        _searchController.clear();
                                        _runQuickSearch();
                                      },
                                    )
                                  : null,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          key: const Key('home_quick_search_btn'),
                          style: layout.isExtraCompact
                              ? FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                )
                              : null,
                          onPressed: _searching ? null : _runQuickSearch,
                          child: const Text('Ara'),
                        ),
                      ],
                    ),
                  ),
                  if (_searching) ...<Widget>[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(),
                  ] else if (_hasSearched) ...<Widget>[
                    const SizedBox(height: 12),
                    if (_searchHits.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          'Bu arama için eşleşen bölüm bulunamadı.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                      )
                    else
                      ..._searchHits.map(
                        (hit) => Column(
                          children: <Widget>[
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                '${hit.passage.workTitle} · ${hit.passage.chapterPath}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  hit.passage.originalText
                                      .replaceAll('\n', ' '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => widget.onOpenReader(
                                workId: hit.passage.workId,
                                initialPassageId: hit.passage.id,
                                langCode: settings.selectedLangCode,
                              ),
                            ),
                            const Divider(height: 1),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // 3. Daily Streak & Quick-Start RLL Learning Card
          HomeStreakCard(onOpenLearningTab: widget.onOpenLearningTab),
          const SizedBox(height: 16),

          // 4. Direct Invitation to Ask (Sor)
          Card(
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
            child: Padding(
              padding: EdgeInsets.all(layout.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.auto_awesome_rounded,
                        color: theme.colorScheme.primary,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Bir Durum Anlat veya Soru Sor',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'İlgili Risale-i Nur pasajlarını hem özgün metniyle hem de anlaşılır günümüz Türkçesiyle görün.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      FilledButton.icon(
                        key: const Key('home_tell_story_button'),
                        onPressed: () => widget.onOpenGuidanceTab(),
                        icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
                        label: const Text('Soru Sor'),
                      ),
                      ..._quickPrompts.map(
                        (item) => ActionChip(
                          avatar: Icon(item.icon, size: 16),
                          label: Text(item.label),
                          onPressed: () =>
                              widget.onOpenGuidanceTab(initialPrompt: item.prompt),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _langDisplayName(String code) {
    return switch (code.toLowerCase()) {
      'ar' => 'العربية',
      'en' => 'English',
      _ => 'Türkçe',
    };
  }
}
