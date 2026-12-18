import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.corpusReadPort,
    required this.onOpenReader,
  });

  final CorpusReadPort corpusReadPort;
  final void Function({required String workId, PassageId? initialPassageId})
      onOpenReader;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  List<WorkSummary> _works = const <WorkSummary>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await widget.corpusReadPort.listWorks();
    if (!mounted) return;
    res.fold(
      onSuccess: (works) => setState(() {
        _works = works;
        _loading = false;
      }),
      onFailure: (_) => setState(() => _loading = false),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        Text(
          'Kitaplar ve Baskı Kaynağı',
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Her eser yayıncı baskısı, lisans kodu ve SHA-256 bütünlük denetimiyle birlikte açılır.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        if (_loading)
          const Center(child: CircularProgressIndicator())
        else
          ..._works.map(
            (work) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Card(
                child: ListTile(
                  contentPadding: const EdgeInsets.all(16),
                  title: Text(
                    work.canonicalTitle,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('Yayıncı: ${work.publisherName}'),
                        Text(
                          'Baskı: ${work.editionId} · ${work.passageCount} pasaj',
                        ),
                        if (work.licenseDocRef != null)
                          Text('İzin Kodu: ${work.licenseDocRef}'),
                      ],
                    ),
                  ),
                  trailing: const Icon(Icons.arrow_forward_ios, size: 18),
                  onTap: () => widget.onOpenReader(workId: work.workId),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
