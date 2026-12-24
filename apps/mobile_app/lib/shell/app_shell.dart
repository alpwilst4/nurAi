import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
import 'package:feature_learning/feature_learning.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:learning_domain/learning_domain.dart';
import 'package:vault_domain/vault_domain.dart';

import '../features/audio/mini_audio_player_bar.dart';
import '../features/guidance/guidance_page.dart';
import '../features/home/home_page.dart';
import '../features/learning/learning_hub_page.dart';
import '../features/learning/learning_notification_sheet.dart';
import '../features/library/library_page.dart';
import '../features/packages/pack_and_model_manager_page.dart';
import '../features/reader/reader_page.dart';
import '../features/saved/saved_page.dart';
import '../features/settings/settings_page.dart';
import '../services/ai_provider_config.dart';
import '../services/app_endpoints_config.dart';
import '../services/bubble_tts_service.dart';
import '../services/chatgpt_oauth_service.dart';
import '../services/edge_worker_http_clients.dart';
import '../services/native_device_runtime_bridge.dart';
import '../services/on_device_speech_service.dart';
import '../services/pack_and_model_manager.dart';
import '../services/passage_plain_turkish_explainer.dart';
import '../services/switchable_inference_engine.dart';
import '../theme/app_theme.dart';
import '../theme/responsive_layout.dart';

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.locator,
    required this.settingsController,
    this.openLearningTabListenable,
  });

  final GetIt locator;
  final ReadingSettingsController settingsController;
  final ValueNotifier<int>? openLearningTabListenable;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  static const int _homeTabIndex = 0;
  static const int _libraryTabIndex = 1;
  static const int _learningTabIndex = 2;
  static const int _guidanceTabIndex = 3;
  static const int _savedTabIndex = 4;

  int _selectedIndex = _homeTabIndex;
  late final GuidanceBloc _guidanceBloc;
  late final LearningBloc _learningBloc;
  final ValueNotifier<int> _vaultRevision = ValueNotifier<int>(0);
  final ValueNotifier<String?> _pendingGuidancePrompt =
      ValueNotifier<String?>(null);
  final ValueNotifier<GuidanceOpenSessionRequest?> _pendingGuidanceSession =
      ValueNotifier<GuidanceOpenSessionRequest?>(null);

  @override
  void initState() {
    super.initState();
    _guidanceBloc = widget.locator<GuidanceBloc>();
    _learningBloc = widget.locator<LearningBloc>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _learningBloc.add(const LearningDashboardRequested());
    });
    widget.openLearningTabListenable?.addListener(_onExternalOpenLearning);
  }

  @override
  void dispose() {
    widget.openLearningTabListenable?.removeListener(_onExternalOpenLearning);
    _vaultRevision.dispose();
    _pendingGuidancePrompt.dispose();
    _pendingGuidanceSession.dispose();
    _guidanceBloc.close();
    _learningBloc.close();
    super.dispose();
  }

  void _onExternalOpenLearning() {
    if (!mounted) return;
    _switchTab(_learningTabIndex);
    _learningBloc.add(const LearningDashboardRequested());
  }

  void _notifyVaultChanged() {
    _vaultRevision.value++;
  }

  void _unfocusActiveInput() {
    AppResponsive.dismissKeyboard();
  }

  void _stopVoiceIfActive() {
    final speech = widget.locator<OnDeviceSpeechInputPort>();
    if (speech.isListening) {
      speech.stopListening();
    }
  }

  void _openPackManager() {
    _unfocusActiveInput();
    _stopVoiceIfActive();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PackAndModelManagerPage(
          manager: widget.locator<PackAndModelManager>(),
        ),
      ),
    );
  }

  void _openLearningNotificationSheet() {
    final settings = _learningBloc.state.dashboard?.notificationSettings ??
        NotificationScheduleSettings.defaults();
    showLearningNotificationSheet(
      context: context,
      initialSettings: settings,
      onSave: (next) {
        _learningBloc.add(LearningNotificationSettingsUpdated(next));
      },
    );
  }

  void _openSettings() {
    _unfocusActiveInput();
    _stopVoiceIfActive();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(
          settingsController: widget.settingsController,
          aiProviderController: widget.locator<AiProviderController>(),
          chatGptOAuthService: widget.locator<ChatGptOAuthService>(),
          switchableEngine: widget.locator<SwitchableInferenceEngine>(),
          onOpenPackManager: _openPackManager,
          onOpenLearningNotifications: _openLearningNotificationSheet,
        ),
      ),
    );
  }

  void _openGuidanceTab({String? initialPrompt}) {
    _unfocusActiveInput();
    setState(() => _selectedIndex = _guidanceTabIndex);
    if (initialPrompt != null && initialPrompt.trim().isNotEmpty) {
      _pendingGuidancePrompt.value = initialPrompt.trim();
    }
  }

  void _openGuidanceSession({
    required String sessionId,
    int? targetTurnIndex,
  }) {
    _unfocusActiveInput();
    setState(() => _selectedIndex = _guidanceTabIndex);
    _pendingGuidanceSession.value = GuidanceOpenSessionRequest(
      sessionId: sessionId,
      targetTurnIndex: targetTurnIndex,
    );
  }

  void _openReader({
    required String workId,
    PassageId? initialPassageId,
    String? langCode,
  }) {
    _unfocusActiveInput();
    _stopVoiceIfActive();
    final effectiveLang =
        langCode ?? widget.settingsController.value.selectedLangCode;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(
          workId: workId,
          initialPassageId: initialPassageId,
          initialLangCode: effectiveLang,
          corpusReadPort: widget.locator<CorpusReadPort>(),
          lexiconPort: widget.locator<LexiconLookupPort>(),
          alignmentPort: widget.locator<PassageAlignmentPort>(),
          vaultPort: widget.locator<PersonalVaultPort>(),
          audioPort: widget.locator<AudioPlaybackPort>(),
          integrityVerifier: widget.locator<CitationIntegrityVerifier>(),
          settingsController: widget.settingsController,
          explainer: widget.locator<PassagePlainTurkishExplainer>(),
          isLocalAiReady:
              widget.locator<PackAndModelManager>().isLocalModelReady ||
                  widget.locator<AppEndpointsConfig>().isCloudProxyConfigured ||
                  widget
                      .locator<AiProviderController>()
                      .value
                      .isCloudActiveAndReady,
          feedbackClient: widget.locator<ZeroPiiFeedbackClientPort>(),
          vaultRevision: _vaultRevision,
          onVaultChanged: _notifyVaultChanged,
        ),
      ),
    );
  }

  void _switchTab(int index) {
    _unfocusActiveInput();
    if (_selectedIndex == _guidanceTabIndex && index != _guidanceTabIndex) {
      _stopVoiceIfActive();
    }
    setState(() => _selectedIndex = index);
    if (index == _savedTabIndex) {
      _notifyVaultChanged();
    } else if (index == _learningTabIndex) {
      _learningBloc.add(const LearningDashboardRequested());
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = widget.locator<PackAndModelManager>();
    final explainer = widget.locator<PassagePlainTurkishExplainer>();
    final layout = AppResponsive.of(context);
    final navHeight = widget.settingsController.value.easyView
        ? (layout.isShortViewport ? 62.0 : 76.0)
        : layout.navBarHeight;

    final pages = <Widget>[
      HomePage(
        corpusReadPort: widget.locator<CorpusReadPort>(),
        hybridSearchPort: widget.locator<HybridSearchPort>(),
        audioPort: widget.locator<AudioPlaybackPort>(),
        settingsController: widget.settingsController,
        onOpenReader: _openReader,
        onOpenGuidanceTab: _openGuidanceTab,
        onOpenLibraryTab: () => _switchTab(_libraryTabIndex),
        onOpenLearningTab: () => _switchTab(_learningTabIndex),
        onOpenSettings: _openSettings,
      ),
      LibraryPage(
        corpusReadPort: widget.locator<CorpusReadPort>(),
        settingsController: widget.settingsController,
        onOpenReader: _openReader,
        onOpenSettings: _openSettings,
        vaultPort: widget.locator<PersonalVaultPort>(),
        vaultRevision: _vaultRevision,
        onVaultChanged: _notifyVaultChanged,
      ),
      LearningHubPage(
        settingsController: widget.settingsController,
        onOpenReader: ({required String workId, PassageId? initialPassageId}) =>
            _openReader(
          workId: workId,
          initialPassageId: initialPassageId,
        ),
      ),
      GuidancePage(
        onOpenReader: _openReader,
        chatHistoryPort: widget.locator<ChatHistoryPort>(),
        vaultPort: widget.locator<PersonalVaultPort>(),
        vaultRevision: _vaultRevision,
        onVaultChanged: _notifyVaultChanged,
        pendingSessionRequestListenable: _pendingGuidanceSession,
        corpusReadPort: widget.locator<CorpusReadPort>(),
        speechInputPort: widget.locator<OnDeviceSpeechInputPort>(),
        telemetryPort: widget.locator<DeviceTelemetryPort>(),
        feedbackClient: widget.locator<ZeroPiiFeedbackClientPort>(),
        explainer: explainer,
        lexiconPort: widget.locator<LexiconLookupPort>(),
        aiProviderController: widget.locator<AiProviderController>(),
        chatGptOAuthService: widget.locator<ChatGptOAuthService>(),
        bubbleTtsController: widget.locator<BubbleTtsController>(),
        onOpenSettings: _openSettings,
        onOpenPackManager: _openPackManager,
        initialLocalModelInstalled: manager.isLocalModelReady,
        isCloudProxyConfigured:
            widget.locator<AppEndpointsConfig>().isCloudProxyConfigured,
        pendingPromptListenable: _pendingGuidancePrompt,
        isActiveTab: _selectedIndex == _guidanceTabIndex,
        onWarmUpCloudProxy: () =>
            widget.locator<SwitchableInferenceEngine>().warmUpIfCloudProxy(),
        lastInferenceFailureProvider: () =>
            widget.locator<SwitchableInferenceEngine>().lastFailureMessage,
      ),
      SavedPage(
        vaultPort: widget.locator<PersonalVaultPort>(),
        vaultCryptoPort: widget.locator<VaultCryptoPort>(),
        corpusReadPort: widget.locator<CorpusReadPort>(),
        chatHistoryPort: widget.locator<ChatHistoryPort>(),
        vaultRevision: _vaultRevision,
        onVaultChanged: _notifyVaultChanged,
        onOpenReader: _openReader,
        onOpenChatSession: _openGuidanceSession,
        e2eeSyncClient: widget.locator<E2eeSyncClientPort>(),
      ),
    ];

    return MultiBlocProvider(
      providers: <BlocProvider<dynamic>>[
        BlocProvider<GuidanceBloc>.value(value: _guidanceBloc),
        BlocProvider<LearningBloc>.value(value: _learningBloc),
      ],
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: <Widget>[
              Expanded(
                child: IndexedStack(
                  index: _selectedIndex,
                  children: <Widget>[
                    for (var i = 0; i < pages.length; i++)
                      ExcludeFocus(
                        excluding: _selectedIndex != i,
                        child: pages[i],
                      ),
                  ],
                ),
              ),
              MiniAudioPlayerBar(
                audioPort: widget.locator<AudioPlaybackPort>(),
              ),
            ],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          height: navHeight,
          selectedIndex: _selectedIndex,
          onDestinationSelected: _switchTab,
          destinations: const <NavigationDestination>[
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home_rounded),
              label: 'Ana Sayfa',
            ),
            NavigationDestination(
              icon: Icon(Icons.menu_book_outlined),
              selectedIcon: Icon(Icons.menu_book_rounded),
              label: 'Kitaplar',
            ),
            NavigationDestination(
              icon: Icon(Icons.school_outlined),
              selectedIcon: Icon(Icons.school_rounded),
              label: 'Öğren',
            ),
            NavigationDestination(
              icon: Icon(Icons.auto_awesome_outlined),
              selectedIcon: Icon(Icons.auto_awesome_rounded),
              label: 'Sor',
            ),
            NavigationDestination(
              icon: Icon(Icons.bookmark_border_rounded),
              selectedIcon: Icon(Icons.bookmark_rounded),
              label: 'Kaydedilenler',
            ),
          ],
        ),
      ),
    );
  }
}
