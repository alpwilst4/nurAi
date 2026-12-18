import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.corpusReadPort,
    required this.hybridSearchPort,
    required this.audioPort,
    required this.settingsController,
    required this.onOpenReader,
    required this.onOpenGuidanceTab,
    this.onOpenPackManager,
  });

  final CorpusReadPort corpusReadPort;
  final HybridSearchPort hybridSearchPort;
  final AudioPlaybackPort audioPort;
  final ReadingSettingsController settingsController;
  final void Function({required String workId, PassageId? initialPassageId})
      onOpenReader;
  final VoidCallback onOpenGuidanceTab;
  final VoidCallback? onOpenPackManager;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _searchController = TextEditingController();
  List<WorkSummary> _works = const <WorkSummary>[];
  List<VerifiedCitation> _searchHits = const <VerifiedCitation>[];
  bool _loadingWorks = true;
  bool _hasSearched = false;

  @override
  void initState() {
    super.initState();
    _loadWorks();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadWorks() async {
    final res = await widget.corpusReadPort.listWorks();
    if (!mounted) return;
    res.fold(
      onSuccess: (works) {
        setState(() {
          _works = works;
          _loadingWorks = false;
        });
      },
      onFailure: (_) {
        setState(() => _loadingWorks = false);
      },
    );
  }

  Future<void> _runQuickSearch() async {
    final q = _searchController.text.trim();
    if (q.isEmpty) {
      setState(() {
        _searchHits = const <VerifiedCitation>[];
        _hasSearched = false;
      });
      return;
    }
    final res = await widget.hybridSearchPort.searchPassages(
      query: q,
      themeCodes: const <String>[],
      limit: 5,
    );
    if (!mounted) return;
    res.fold(
      onSuccess: (hits) {
        setState(() {
          _searchHits = hits;
          _hasSearched = true;
        });
      },
      onFailure: (_) {
        setState(() {
          _searchHits = const <VerifiedCitation>[];
          _hasSearched = true;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = widget.settingsController.value;
    final firstWork = _works.isNotEmpty ? _works.first : null;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        // Top accessibility & language bar (PDF Section 13)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: <Widget>[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.auto_stories, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Risale-i Nur AI',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilterChip(
                  key: const Key('easy_view_toggle'),
                  selected: settings.easyView,
                  label: const Text('Kolay Görünüm'),
                  onSelected: (_) => widget.settingsController.toggleEasyView(),
                ),
                ActionChip(
                  key: const Key('palette_cycle_button'),
                  avatar: const Icon(Icons.contrast, size: 18),
                  label: Text(
                    switch (settings.palette) {
                      AppPaletteMode.daylightPaper => 'Kâğıt',
                      AppPaletteMode.night => 'Gece',
                      AppPaletteMode.highContrast => 'Kontrast',
                    },
                  ),
                  onPressed: widget.settingsController.cyclePalette,
                ),
                if (widget.onOpenPackManager != null)
                  ActionChip(
                    key: const Key('home_pack_manager_button'),
                    avatar: const Icon(Icons.download_for_offline, size: 18),
                    label: const Text('Paketler & AI'),
                    onPressed: widget.onOpenPackManager,
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Focus Card: Immediate reading with ZERO login/onboarding gate
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'OKUMAYA BAŞLA · ÇEVRİMDIŞI KÜTÜPHANE',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.secondary,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(height: 8),
                if (_loadingWorks)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: CircularProgressIndicator(),
                  )
                else if (firstWork != null) ...<Widget>[
                  Text(
                    firstWork.canonicalTitle,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${firstWork.publisherName} · ${firstWork.passageCount} pasaj · Hesapsız ve reklamsız',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: <Widget>[
                      FilledButton.icon(
                        key: const Key('home_read_now_button'),
                        onPressed: () =>
                            widget.onOpenReader(workId: firstWork.workId),
                        icon: const Icon(Icons.menu_book),
                        label: const Text('Oku'),
                      ),
                      OutlinedButton.icon(
                        key: const Key('home_listen_now_button'),
                        onPressed: () async {
                          final pRes = await widget.corpusReadPort
                              .listPassagesForWork(firstWork.workId);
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
                        icon: const Icon(Icons.headphones),
                        label: const Text('Dinle'),
                      ),
                      OutlinedButton.icon(
                        key: const Key('home_tell_story_button'),
                        onPressed: widget.onOpenGuidanceTab,
                        icon: const Icon(Icons.psychology_alt),
                        label: const Text('Olay Anlat / Sor'),
                      ),
                    ],
                  ),
                ] else
                  const Text('Henüz yüklü kitap paketi bulunamadı.'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // Quick Local Search (No LLM needed: umutsuzluk -> yeis)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Kelime veya Konu Ara (Yerel Arama)',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        key: const Key('home_quick_search_field'),
                        controller: _searchController,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _runQuickSearch(),
                        decoration: const InputDecoration(
                          hintText: 'Ör. umutsuzluk, tevekkül, vesvese',
                          prefixIcon: Icon(Icons.search),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const Key('home_quick_search_btn'),
                      onPressed: _runQuickSearch,
                      child: const Text('Ara'),
                    ),
                  ],
                ),
                if (_hasSearched) ...<Widget>[
                  const SizedBox(height: 12),
                  if (_searchHits.isEmpty)
                    const Text('Bu arama için eşleşen pasaj bulunamadı.')
                  else
                    ..._searchHits.map(
                      (hit) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${hit.passage.workTitle} · ${hit.passage.chapterPath}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${hit.passage.pageRef} — ${hit.passage.originalText}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => widget.onOpenReader(
                          workId: hit.passage.workId,
                          initialPassageId: hit.passage.id,
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
