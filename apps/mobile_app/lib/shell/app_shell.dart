import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:vault_domain/vault_domain.dart';

import '../features/audio/mini_audio_player_bar.dart';
import '../features/guidance/guidance_page.dart';
import '../features/home/home_page.dart';
import '../features/library/library_page.dart';
import '../features/packages/pack_and_model_manager_page.dart';
import '../features/reader/reader_page.dart';
import '../features/saved/saved_page.dart';
import '../services/edge_worker_http_clients.dart';
import '../services/native_device_runtime_bridge.dart';
import '../services/on_device_speech_service.dart';
import '../services/pack_and_model_manager.dart';
import '../theme/app_theme.dart';

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.locator,
    required this.settingsController,
  });

  final GetIt locator;
  final ReadingSettingsController settingsController;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _selectedIndex = 0;
  late final GuidanceBloc _guidanceBloc;
  final ValueNotifier<int> _vaultRevision = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    _guidanceBloc = widget.locator<GuidanceBloc>();
  }

  @override
  void dispose() {
    _vaultRevision.dispose();
    _guidanceBloc.close();
    super.dispose();
  }

  void _notifyVaultChanged() {
    _vaultRevision.value++;
  }

  void _openPackManager() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PackAndModelManagerPage(
          manager: widget.locator<PackAndModelManager>(),
        ),
      ),
    );
  }

  void _openReader({required String workId, PassageId? initialPassageId}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(
          workId: workId,
          initialPassageId: initialPassageId,
          corpusReadPort: widget.locator<CorpusReadPort>(),
          lexiconPort: widget.locator<LexiconLookupPort>(),
          alignmentPort: widget.locator<PassageAlignmentPort>(),
          vaultPort: widget.locator<PersonalVaultPort>(),
          audioPort: widget.locator<AudioPlaybackPort>(),
          integrityVerifier: widget.locator<CitationIntegrityVerifier>(),
          settingsController: widget.settingsController,
          feedbackClient: widget.locator<ZeroPiiFeedbackClientPort>(),
          onVaultChanged: _notifyVaultChanged,
        ),
      ),
    );
  }

  void _switchTab(int index) {
    setState(() => _selectedIndex = index);
    if (index == 3) {
      _notifyVaultChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      HomePage(
        corpusReadPort: widget.locator<CorpusReadPort>(),
        hybridSearchPort: widget.locator<HybridSearchPort>(),
        audioPort: widget.locator<AudioPlaybackPort>(),
        settingsController: widget.settingsController,
        onOpenReader: _openReader,
        onOpenGuidanceTab: () => _switchTab(2),
        onOpenPackManager: _openPackManager,
      ),
      LibraryPage(
        corpusReadPort: widget.locator<CorpusReadPort>(),
        onOpenReader: _openReader,
      ),
      GuidancePage(
        onOpenReader: _openReader,
        speechInputPort: widget.locator<OnDeviceSpeechInputPort>(),
        telemetryPort: widget.locator<DeviceTelemetryPort>(),
        feedbackClient: widget.locator<ZeroPiiFeedbackClientPort>(),
        onOpenPackManager: _openPackManager,
        initialLocalModelInstalled:
            widget.locator<PackAndModelManager>().isLocalModelReady,
      ),
      SavedPage(
        vaultPort: widget.locator<PersonalVaultPort>(),
        vaultCryptoPort: widget.locator<VaultCryptoPort>(),
        corpusReadPort: widget.locator<CorpusReadPort>(),
        vaultRevision: _vaultRevision,
        onOpenReader: _openReader,
        e2eeSyncClient: widget.locator<E2eeSyncClientPort>(),
      ),
    ];

    return BlocProvider<GuidanceBloc>.value(
      value: _guidanceBloc,
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: <Widget>[
              Expanded(
                child: IndexedStack(
                  index: _selectedIndex,
                  children: pages,
                ),
              ),
              MiniAudioPlayerBar(
                audioPort: widget.locator<AudioPlaybackPort>(),
              ),
            ],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _selectedIndex,
          onDestinationSelected: _switchTab,
          destinations: const <NavigationDestination>[
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home),
              label: 'Ana Sayfa',
            ),
            NavigationDestination(
              icon: Icon(Icons.menu_book_outlined),
              selectedIcon: Icon(Icons.menu_book),
              label: 'Kitaplar',
            ),
            NavigationDestination(
              icon: Icon(Icons.psychology_alt_outlined),
              selectedIcon: Icon(Icons.psychology_alt),
              label: 'Sor',
            ),
            NavigationDestination(
              icon: Icon(Icons.bookmark_border),
              selectedIcon: Icon(Icons.bookmark),
              label: 'Kaydedilenler',
            ),
          ],
        ),
      ),
    );
  }
}
