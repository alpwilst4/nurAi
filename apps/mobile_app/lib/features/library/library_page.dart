import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';

enum _LibraryCategory { all, core, smallTreatises, lettersAndHistory }

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.corpusReadPort,
    required this.settingsController,
    required this.onOpenReader,
    this.onOpenSettings,
  });

  final CorpusReadPort corpusReadPort;
  final ReadingSettingsController settingsController;
  final void Function({
    required String workId,
    PassageId? initialPassageId,
    String? langCode,
  }) onOpenReader;
  final VoidCallback? onOpenSettings;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final TextEditingController _searchController = TextEditingController();
  final TurkishTextNormalizer _normalizer = const TurkishTextNormalizer();

  List<WorkSummary> _allWorks = const <WorkSummary>[];
  Map<String, List<String>> _availableLangsByWork = const <String, List<String>>{};
  List<String> _availableLanguages = const <String>['tr'];
  _LibraryCategory _selectedCategory = _LibraryCategory.all;
  String _searchQuery = '';
  bool _loading = true;

  static const Set<String> _coreWorkIds = <String>{
    'WORK-SOZLER',
    'WORK-MEKTUBAT',
    'WORK-LEM-ALAR',
    'WORK-SUALAR',
    'WORK-MESNEVI-I-NURIYE',
    'WORK-I-SARAT-UL-I-CAZ',
    'WORK-ASA-YI-MUSA',
    'WORK-SIKKE-I-TASDIK-I-GAYBI',
    'WORK-I-MAN-KUFUR-MUVAZENELERI',
  };

  static const Set<String> _letterAndHistoryWorkIds = <String>{
    'WORK-BARLA-LAHIKASI',
    'WORK-KASTAMONU-LAHIKASI',
    'WORK-EMIRDAG-LAHIKASI',
    'WORK-TARIHCE-I-HAYAT',
    'WORK-HIZMET-REHBERI',
    'WORK-DIVAN-I-HARB-I-ORFI',
    'WORK-ASAR-I-BEDIIYE',
  };

  @override
  void initState() {
    super.initState();
    widget.settingsController.addListener(_onSettingsChanged);
    _load();
  }

  @override
  void dispose() {
    widget.settingsController.removeListener(_onSettingsChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final res = await widget.corpusReadPort.listWorks();
    if (!mounted) return;
    res.fold(
      onSuccess: (works) {
        final langsByWork = <String, Set<String>>{};
        final langSet = <String>{};
        for (final w in works) {
          final code = w.langCode.toLowerCase();
          langSet.add(code);
          langsByWork.putIfAbsent(w.workId, () => <String>{}).add(code);
        }
        const preferred = <String>['tr', 'ar', 'en'];
        final orderedLangs = <String>[
          for (final l in preferred)
            if (langSet.contains(l)) l,
          ...langSet.where((l) => !preferred.contains(l)).toList()..sort(),
        ];
        final orderedByWork = <String, List<String>>{
          for (final entry in langsByWork.entries)
            entry.key: <String>[
              for (final l in preferred)
                if (entry.value.contains(l)) l,
              ...entry.value.where((l) => !preferred.contains(l)).toList()..sort(),
            ],
        };
        setState(() {
          _allWorks = works;
          _availableLangsByWork = orderedByWork;
          _availableLanguages =
              orderedLangs.isEmpty ? const <String>['tr'] : orderedLangs;
          _loading = false;
        });
      },
      onFailure: (_) => setState(() => _loading = false),
    );
  }

  _LibraryCategory _categoryOf(String workId) {
    if (_coreWorkIds.contains(workId)) return _LibraryCategory.core;
    if (_letterAndHistoryWorkIds.contains(workId)) {
      return _LibraryCategory.lettersAndHistory;
    }
    return _LibraryCategory.smallTreatises;
  }

  List<WorkSummary> _filteredWorks(String activeLang) {
    final normQ = _normalizer.normalize(_searchQuery);
    return _allWorks.where((w) {
      if (w.langCode.toLowerCase() != activeLang) return false;
      if (_selectedCategory != _LibraryCategory.all &&
          _categoryOf(w.workId) != _selectedCategory) {
        return false;
      }
      if (normQ.isNotEmpty) {
        final normTitle = _normalizer.normalize(w.canonicalTitle);
        if (!normTitle.contains(normQ)) return false;
      }
      return true;
    }).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final selectedLang = widget.settingsController.value.selectedLangCode;
    final activeLang = _availableLanguages.contains(selectedLang)
        ? selectedLang
        : _availableLanguages.first;
    final works = _filteredWorks(activeLang);

    return CalmContentFrame(
      maxWidth: 1120,
      child: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: layout.pagePadding,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Kitaplar',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_langLabel(activeLang)} · ${works.length} eser',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.onOpenSettings != null)
                IconButton.filledTonal(
                  tooltip: 'Ayarlar',
                  onPressed: widget.onOpenSettings,
                  icon: const Icon(Icons.tune_rounded),
                ),
            ],
          ),
          const SizedBox(height: 16),

          // 1-Tap Clean Language Selector
          if (_availableLanguages.length > 1) ...<Widget>[
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                key: const Key('library_lang_selector'),
                showSelectedIcon: !layout.isExtraCompact,
                segments: _availableLanguages
                    .map(
                      (code) => ButtonSegment<String>(
                        value: code,
                        label: Text(
                          _langLabel(code),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(growable: false),
                selected: <String>{activeLang},
                onSelectionChanged: (sel) {
                  if (sel.isNotEmpty) {
                    AppResponsive.dismissKeyboard();
                    widget.settingsController.setSelectedLangCode(sel.first);
                  }
                },
              ),
            ),
            const SizedBox(height: 14),
          ],

          // Instant Book Filter Search
          TextField(
            key: const Key('library_search_input'),
            controller: _searchController,
            autofocus: false,
            textInputAction: TextInputAction.search,
            onTapOutside: (_) => AppResponsive.dismissKeyboard(),
            onSubmitted: (_) => AppResponsive.dismissKeyboard(),
            onChanged: (v) => setState(() => _searchQuery = v),
            decoration: InputDecoration(
              hintText: 'Kitap adı ara (ör. Sözler, Hastalar, Mektubat)',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 12),

          // Clean Category Filter Chips
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                _categoryChip('Tümü', _LibraryCategory.all),
                const SizedBox(width: 8),
                _categoryChip('Ana Külliyat', _LibraryCategory.core),
                const SizedBox(width: 8),
                _categoryChip('Küçük Risaleler', _LibraryCategory.smallTreatises),
                const SizedBox(width: 8),
                _categoryChip(
                  'Lâhikalar & Tarihçe',
                  _LibraryCategory.lettersAndHistory,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          if (_loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: CircularProgressIndicator(),
              ),
            )
          else if (works.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Center(
                  child: Text(
                    'Bu filtreye uyan kitap bulunamadı.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ),
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = layout.gridColumnsFor(constraints.maxWidth);
                if (columns == 1) {
                  return Column(
                    children: works
                        .map(
                          (work) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _BookCard(
                              work: work,
                              availableLangs:
                                  _availableLangsByWork[work.workId] ??
                                      <String>[work.langCode],
                              onTap: () => widget.onOpenReader(
                                workId: work.workId,
                                langCode: activeLang,
                              ),
                            ),
                          ),
                        )
                        .toList(growable: false),
                  );
                }

                final tileExtent =
                    (110.0 * layout.textScale).clamp(110.0, 176.0);
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: works.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    mainAxisExtent: tileExtent,
                  ),
                  itemBuilder: (context, index) {
                    final work = works[index];
                    return _BookCard(
                      work: work,
                      availableLangs: _availableLangsByWork[work.workId] ??
                          <String>[work.langCode],
                      onTap: () => widget.onOpenReader(
                        workId: work.workId,
                        langCode: activeLang,
                      ),
                    );
                  },
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _categoryChip(String label, _LibraryCategory cat) {
    return ChoiceChip(
      label: Text(label),
      selected: _selectedCategory == cat,
      onSelected: (_) => setState(() => _selectedCategory = cat),
    );
  }

  static String _langLabel(String code) {
    return switch (code.toLowerCase()) {
      'ar' => 'العربية',
      'en' => 'English',
      _ => 'Türkçe',
    };
  }
}

class _BookCard extends StatelessWidget {
  const _BookCard({
    required this.work,
    required this.availableLangs,
    required this.onTap,
  });

  final WorkSummary work;
  final List<String> availableLangs;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('book_card_${work.workId}_${work.langCode}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: <Widget>[
              Container(
                width: 44,
                height: 54,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.menu_book_rounded,
                  color: theme.colorScheme.primary,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      work.canonicalTitle,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: <Widget>[
                        Text(
                          '${work.passageCount} bölüm',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                        if (availableLangs.length > 1) ...<Widget>[
                          const SizedBox(width: 8),
                          ...availableLangs.map(
                            (l) => Container(
                              margin: const EdgeInsets.only(right: 4),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: l == work.langCode.toLowerCase()
                                    ? theme.colorScheme.primaryContainer
                                    : theme.colorScheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                l.toUpperCase(),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: l == work.langCode.toLowerCase()
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.outline,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: theme.colorScheme.outline,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
