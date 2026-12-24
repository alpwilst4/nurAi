import 'dart:async';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:vault_domain/vault_domain.dart';

import '../../services/ai_provider_config.dart';
import '../../services/bubble_tts_service.dart';
import '../../services/chatgpt_oauth_service.dart';
import '../../services/edge_worker_http_clients.dart';
import '../../services/native_device_runtime_bridge.dart';
import '../../services/on_device_speech_service.dart';
import '../../services/passage_plain_turkish_explainer.dart';
import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';
import '../common/bookmark_toggle_button.dart';
import '../common/plain_turkish_explanation_box.dart';
import '../feedback/zero_pii_feedback_dialog.dart';
import 'chat_history_sheet.dart';

/// Request passed to [GuidancePage] to jump to a specific local chat session/turn.
final class GuidanceOpenSessionRequest {
  const GuidanceOpenSessionRequest({
    required this.sessionId,
    this.targetTurnIndex,
  });

  final String sessionId;
  final int? targetTurnIndex;
}

final class _QueuedPrompt {
  const _QueuedPrompt({
    required this.id,
    required this.text,
    this.explicitIntent,
  });

  final int id;
  final String text;
  final FollowUpIntent? explicitIntent;
}

final class _GuidanceTurn {
  const _GuidanceTurn({
    required this.question,
    this.answer,
    this.error,
    this.providerFailureNotice,
    this.isPending = false,
    this.isInterrupted = false,
    this.storedTurnIndex,
  });

  final String question;
  final GroundedAnswer? answer;
  final String? error;
  final String? providerFailureNotice;
  final bool isPending;
  final bool isInterrupted;
  final int? storedTurnIndex;

  _GuidanceTurn copyWith({
    GroundedAnswer? answer,
    String? error,
    String? providerFailureNotice,
    bool? isPending,
    bool? isInterrupted,
    int? storedTurnIndex,
  }) {
    return _GuidanceTurn(
      question: question,
      answer: answer ?? this.answer,
      error: error ?? this.error,
      providerFailureNotice:
          providerFailureNotice ?? this.providerFailureNotice,
      isPending: isPending ?? this.isPending,
      isInterrupted: isInterrupted ?? this.isInterrupted,
      storedTurnIndex: storedTurnIndex ?? this.storedTurnIndex,
    );
  }
}

class GuidancePage extends StatefulWidget {
  const GuidancePage({
    super.key,
    required this.onOpenReader,
    this.chatHistoryPort,
    this.vaultPort,
    this.vaultRevision,
    this.onVaultChanged,
    this.pendingSessionRequestListenable,
    this.corpusReadPort,
    this.speechInputPort,
    this.telemetryPort,
    this.feedbackClient,
    this.explainer,
    this.lexiconPort,
    this.aiProviderController,
    this.chatGptOAuthService,
    this.bubbleTtsController,
    this.onOpenSettings,
    this.onOpenPackManager,
    this.initialLocalModelInstalled = false,
    this.isCloudProxyConfigured = false,
    this.pendingPromptListenable,
    this.isActiveTab = true,
    this.onWarmUpCloudProxy,
    this.lastInferenceFailureProvider,
  });

  final void Function({
    required String workId,
    PassageId? initialPassageId,
    String? langCode,
  }) onOpenReader;
  final ChatHistoryPort? chatHistoryPort;
  final PersonalVaultPort? vaultPort;
  final ValueListenable<int>? vaultRevision;
  final VoidCallback? onVaultChanged;
  final ValueListenable<GuidanceOpenSessionRequest?>?
      pendingSessionRequestListenable;
  final CorpusReadPort? corpusReadPort;
  final OnDeviceSpeechInputPort? speechInputPort;
  final DeviceTelemetryPort? telemetryPort;
  final ZeroPiiFeedbackClientPort? feedbackClient;
  final PassagePlainTurkishExplainer? explainer;
  final LexiconLookupPort? lexiconPort;
  final AiProviderController? aiProviderController;
  final ChatGptOAuthService? chatGptOAuthService;
  final BubbleTtsController? bubbleTtsController;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenPackManager;
  final bool initialLocalModelInstalled;
  final bool isCloudProxyConfigured;
  final ValueListenable<String?>? pendingPromptListenable;
  final bool isActiveTab;
  final VoidCallback? onWarmUpCloudProxy;
  final String? Function()? lastInferenceFailureProvider;

  @override
  State<GuidancePage> createState() => _GuidancePageState();
}

class _GuidancePageState extends State<GuidancePage>
    with WidgetsBindingObserver {
  static const List<({String title, String prompt, IconData icon})>
      _examplePrompts = <({String title, String prompt, IconData icon})>[
    (
      title: 'Hastalık ve sabır',
      prompt: 'Hastalığım yüzünden sabrım tükeniyor, kendimi çok yorgun hissediyorum.',
      icon: Icons.healing_outlined,
    ),
    (
      title: 'Geçim sıkıntısı ve gelecek kaygısı',
      prompt: 'İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim.',
      icon: Icons.work_outline_rounded,
    ),
    (
      title: 'Kırgınlık ve öfke',
      prompt: 'Yakın arkadaşım arkamdan konuştu, çok kırgınım ve öfkeliyim.',
      icon: Icons.favorite_border_rounded,
    ),
    (
      title: 'Kavram sohbeti: Tevekkül',
      prompt: 'Risale-i Nur\'da tevekkül kavramı ne demektir, hayatıma nasıl taşıyabilirim?',
      icon: Icons.auto_stories_outlined,
    ),
  ];

  final TextEditingController _inputController = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  final Object _composerTapRegionGroupId = Object();

  final List<_GuidanceTurn> _turns = <_GuidanceTurn>[];
  final List<_QueuedPrompt> _queuedPrompts = <_QueuedPrompt>[];
  int _nextQueueId = 0;
  String? _lastDispatchedText;
  DateTime? _lastDispatchedAt;
  final Set<int> _expandedSourceTurns = <int>{};

  bool get _hasPendingTurn => _turns.any((t) => t.isPending);
  final Map<String, PlainTurkishExplanation> _explanations =
      <String, PlainTurkishExplanation>{};
  final Set<String> _loadingExplanations = <String>{};
  final Set<String> _expandedFullPassages = <String>{};
  final Map<int, GlobalKey> _turnKeys = <int, GlobalKey>{};

  String? _activeSessionId;
  DateTime? _activeSessionCreatedAtUtc;
  String? _activeSessionTitle;
  List<ChatSessionSummary> _recentSessions = const <ChatSessionSummary>[];
  int? _highlightedTurnIndex;
  Map<String, String> _bookmarkIdByPassageId = <String, String>{};
  Set<String> _savedChatSessionIds = <String>{};
  Set<String> _savedChatTurnIds = <String>{};

  late DeviceRuntimeStatus _deviceStatus;
  int _voiceUiSessionId = 0;
  VoiceInputPhase _voicePhase = VoiceInputPhase.idle;
  String? _voiceStatusMessage;
  String _voiceBasePrefix = '';
  double _voiceSoundLevel = 0.0;
  int _voiceElapsedSeconds = 0;
  Timer? _voiceElapsedTimer;
  Timer? _voiceAutoDismissTimer;
  bool _connectingChatGpt = false;
  String? _chatGptConnectStatus;
  bool _chatGptConnectIsError = false;
  ChatModelTier _localModelTierFallback = ChatModelTier.medium;

  bool get _isListeningVoice =>
      _voicePhase == VoiceInputPhase.starting ||
      _voicePhase == VoiceInputPhase.listening;

  bool get _showQuickChatGptConnect =>
      !widget.initialLocalModelInstalled &&
      !widget.isCloudProxyConfigured &&
      widget.aiProviderController != null &&
      widget.chatGptOAuthService != null &&
      !widget.aiProviderController!.value.isCloudActiveAndReady;

  Future<void> _connectChatGptDirectly() async {
    final provider = widget.aiProviderController;
    final oauth = widget.chatGptOAuthService;
    if (provider == null || oauth == null || _connectingChatGpt) return;

    _dismissKeyboard();
    setState(() {
      _connectingChatGpt = true;
      _chatGptConnectStatus =
          'ChatGPT giriş penceresi açılıyor. Onay verdiğinde otomatik bağlanacak...';
      _chatGptConnectIsError = false;
    });

    final res = await oauth.connectWithController(controller: provider);
    if (!mounted) return;
    res.fold(
      onSuccess: (session) {
        setState(() {
          _connectingChatGpt = false;
          _chatGptConnectStatus = null;
          _chatGptConnectIsError = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              session.planCapability == ChatGptPlanCapability.freeBasic
                  ? 'Ücretsiz ChatGPT bağlandı. Limit veya üst seviye gerektiğinde NurAI Bulut yedeği hazır.'
                  : session.accountLabel.isNotEmpty
                      ? 'ChatGPT bağlandı (${session.accountLabel}). Artık sohbete başlayabilirsin!'
                      : 'ChatGPT hesabın bağlandı. Artık sohbete başlayabilirsin!',
            ),
          ),
        );
      },
      onFailure: (failure) {
        setState(() {
          _connectingChatGpt = false;
          _chatGptConnectStatus = failure.message;
          _chatGptConnectIsError = true;
        });
      },
    );
  }

  ChatModelTier get _currentModelTier =>
      widget.aiProviderController?.value.modelTier ?? _localModelTierFallback;

  ResponseSpeedProfile get _currentSpeedProfile => switch (_currentModelTier) {
        ChatModelTier.instant => ResponseSpeedProfile.instant,
        ChatModelTier.medium => ResponseSpeedProfile.medium,
        ChatModelTier.high => ResponseSpeedProfile.high,
      };

  bool _didWarmUpProxy = false;

  void _maybeWarmUpCloudProxy() {
    if (_didWarmUpProxy || !widget.isActiveTab) return;
    final cb = widget.onWarmUpCloudProxy;
    if (cb == null) return;
    _didWarmUpProxy = true;
    cb();
  }

  void _selectModelTier(ChatModelTier tier) {
    _dismissKeyboard();
    final controller = widget.aiProviderController;
    if (controller != null) {
      controller.setModelTier(tier);
    }
    setState(() => _localModelTierFallback = tier);
  }

  void _dismissKeyboard() {
    AppResponsive.dismissKeyboard(_inputFocusNode);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _inputFocusNode.addListener(_onInputFocusChanged);
    _deviceStatus = DeviceRuntimeStatus(
      tier: widget.initialLocalModelInstalled
          ? DeviceCapabilityTier.tier8GbStandardLlm
          : DeviceCapabilityTier.tier3GbLibraryOnly,
      isLocalModelInstalled: widget.initialLocalModelInstalled,
    );
    _loadHardwareTelemetry();
    _refreshRecentSessions();
    _refreshVaultBookmarkState();
    widget.vaultRevision?.addListener(_refreshVaultBookmarkState);
    widget.pendingSessionRequestListenable
        ?.addListener(_onPendingSessionRequestChanged);
    widget.aiProviderController?.addListener(_onProviderChanged);
    widget.pendingPromptListenable?.addListener(_onPendingPromptChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _consumePendingPrompt();
      _consumePendingSessionRequest();
      _maybeWarmUpCloudProxy();
    });
  }

  @override
  void didUpdateWidget(covariant GuidancePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActiveTab &&
        !widget.isActiveTab &&
        (_isListeningVoice || _voiceStatusMessage != null)) {
      unawaited(_stopVoiceInput(clearStatus: true));
    }
    if (!oldWidget.isActiveTab && widget.isActiveTab) {
      _maybeWarmUpCloudProxy();
    }
    if (oldWidget.vaultRevision != widget.vaultRevision) {
      oldWidget.vaultRevision?.removeListener(_refreshVaultBookmarkState);
      widget.vaultRevision?.addListener(_refreshVaultBookmarkState);
    }
    if (oldWidget.vaultPort != widget.vaultPort) {
      _refreshVaultBookmarkState();
    }
    if (oldWidget.pendingSessionRequestListenable !=
        widget.pendingSessionRequestListenable) {
      oldWidget.pendingSessionRequestListenable
          ?.removeListener(_onPendingSessionRequestChanged);
      widget.pendingSessionRequestListenable
          ?.addListener(_onPendingSessionRequestChanged);
    }
    if (oldWidget.pendingPromptListenable != widget.pendingPromptListenable) {
      oldWidget.pendingPromptListenable?.removeListener(_onPendingPromptChanged);
      widget.pendingPromptListenable?.addListener(_onPendingPromptChanged);
    }
    if (oldWidget.aiProviderController != widget.aiProviderController) {
      oldWidget.aiProviderController?.removeListener(_onProviderChanged);
      widget.aiProviderController?.addListener(_onProviderChanged);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isListeningVoice &&
        (state == AppLifecycleState.inactive ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      unawaited(_stopVoiceInput(clearStatus: true));
    }
  }

  void _onInputFocusChanged() {
    // If user taps the TextField to type/edit with keyboard while dictating,
    // gracefully end voice listening while preserving the dictated text.
    if (_inputFocusNode.hasFocus && _isListeningVoice) {
      unawaited(_stopVoiceInput(clearStatus: true, revertText: false));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _inputFocusNode.removeListener(_onInputFocusChanged);
    widget.vaultRevision?.removeListener(_refreshVaultBookmarkState);
    widget.pendingSessionRequestListenable
        ?.removeListener(_onPendingSessionRequestChanged);
    widget.aiProviderController?.removeListener(_onProviderChanged);
    widget.pendingPromptListenable?.removeListener(_onPendingPromptChanged);
    _voiceUiSessionId++;
    _cancelVoiceTimers();
    _voicePhase = VoiceInputPhase.idle;
    _voiceStatusMessage = null;
    widget.speechInputPort?.stopListening();
    unawaited(widget.bubbleTtsController?.stop());
    _inputFocusNode.dispose();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onProviderChanged() {
    if (mounted) setState(() {});
  }

  void _onPendingPromptChanged() {
    _consumePendingPrompt();
  }

  void _onPendingSessionRequestChanged() {
    _consumePendingSessionRequest();
  }

  void _consumePendingSessionRequest() {
    final listenable = widget.pendingSessionRequestListenable;
    final req = listenable?.value;
    if (req == null) return;
    if (listenable is ValueNotifier<GuidanceOpenSessionRequest?>) {
      listenable.value = null;
    }
    unawaited(
      _restoreSession(req.sessionId, targetTurnIndex: req.targetTurnIndex),
    );
  }

  Future<void> _refreshVaultBookmarkState() async {
    final port = widget.vaultPort;
    if (port == null) return;
    final results = await Future.wait<Object>(<Future<Object>>[
      port.listBookmarks(),
      port.listSavedChatSessions(),
      port.listSavedChatTurns(),
    ]);
    if (!mounted) return;
    final bmRes = results[0] as Result<List<UserBookmark>, DomainFailure>;
    final sessRes = results[1] as Result<List<SavedChatSession>, DomainFailure>;
    final turnRes = results[2] as Result<List<SavedChatTurn>, DomainFailure>;

    final nextPassages = <String, String>{};
    if (bmRes case Success<List<UserBookmark>, DomainFailure>(:final value)) {
      for (final bm in value) {
        nextPassages[bm.passageId.value] = bm.bookmarkId;
      }
    }
    final nextSessions = <String>{};
    if (sessRes
        case Success<List<SavedChatSession>, DomainFailure>(:final value)) {
      for (final s in value) {
        nextSessions.add(s.sessionId);
      }
    }
    final nextTurns = <String>{};
    if (turnRes case Success<List<SavedChatTurn>, DomainFailure>(:final value)) {
      for (final t in value) {
        nextTurns.add(t.savedTurnId);
      }
    }
    setState(() {
      _bookmarkIdByPassageId = nextPassages;
      _savedChatSessionIds = nextSessions;
      _savedChatTurnIds = nextTurns;
    });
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

  String _savedTurnIdFor(int turnIndex, _GuidanceTurn turn) {
    final sessionId = _activeSessionId;
    if (sessionId != null) {
      return 'saved-turn-$sessionId-${turn.storedTurnIndex ?? turnIndex}';
    }
    return 'saved-turn-local-$turnIndex-${turn.question.hashCode.abs()}';
  }

  Future<void> _toggleSaveSession(String sessionId) async {
    final port = widget.vaultPort;
    if (port == null) return;
    final isSaved = _savedChatSessionIds.contains(sessionId);
    if (isSaved) {
      final res = await port.deleteChatSessionBookmark(sessionId);
      if (res.isFailure) return;
      if (mounted) {
        setState(() {
          _savedChatSessionIds = Set<String>.from(_savedChatSessionIds)
            ..remove(sessionId);
        });
      }
      widget.onVaultChanged?.call();
      _showSnack('Sohbet kaydedilenlerden kaldırıldı.');
      return;
    }

    if (widget.chatHistoryPort != null && _activeSessionId == sessionId) {
      final now = DateTime.now().toUtc();
      await widget.chatHistoryPort!.upsertChatSession(
        sessionId: sessionId,
        title: _activeSessionTitle ?? 'Yeni Sohbet',
        createdAtUtc: _activeSessionCreatedAtUtc ?? now,
        updatedAtUtc: now,
      );
    }
    final res = await port.saveChatSessionBookmark(
      sessionId: sessionId,
      savedAtUtc: DateTime.now().toUtc(),
    );
    if (res.isFailure) return;
    if (mounted) {
      setState(() {
        _savedChatSessionIds = Set<String>.from(_savedChatSessionIds)
          ..add(sessionId);
      });
    }
    widget.onVaultChanged?.call();
    _showSnack('Sohbet kaydedilenlere eklendi.');
  }

  Future<void> _toggleSaveTurn(
    int turnIndex,
    _GuidanceTurn turn,
    GroundedAnswer answer,
  ) async {
    final port = widget.vaultPort;
    if (port == null) return;
    final savedTurnId = _savedTurnIdFor(turnIndex, turn);
    if (_savedChatTurnIds.contains(savedTurnId)) {
      final res = await port.deleteSavedChatTurn(savedTurnId);
      if (res.isFailure) return;
      if (mounted) {
        setState(() {
          _savedChatTurnIds = Set<String>.from(_savedChatTurnIds)
            ..remove(savedTurnId);
        });
      }
      widget.onVaultChanged?.call();
      _showSnack('Yanıt kaydedilenlerden kaldırıldı.');
      return;
    }

    final (answerKind, replyText) = _serializeAnswerForStorage(answer);
    final citedIds = _extractCitations(answer)
        .map((c) => c.passage.id)
        .toList(growable: false);
    final savedTurn = SavedChatTurn(
      savedTurnId: savedTurnId,
      sessionId: _activeSessionId,
      turnIndex: turn.storedTurnIndex ?? turnIndex,
      sessionTitle: _activeSessionTitle ?? _deriveSessionTitle(turn.question),
      questionText: turn.question,
      replyText: replyText,
      answerKind: answerKind,
      citedPassageIds: citedIds,
      savedAtUtc: DateTime.now().toUtc(),
    );
    final res = await port.saveChatTurnBookmark(savedTurn);
    if (res.isFailure) return;
    if (mounted) {
      setState(() {
        _savedChatTurnIds = Set<String>.from(_savedChatTurnIds)
          ..add(savedTurnId);
      });
    }
    widget.onVaultChanged?.call();
    _showSnack('Yanıt kaydedilenlere eklendi.');
  }

  Future<void> _toggleSaveCitedPassage(Passage passage) async {
    final port = widget.vaultPort;
    if (port == null) return;
    final key = passage.id.value;
    final existingId = _bookmarkIdByPassageId[key];
    if (existingId != null) {
      final res = await port.deleteBookmark(existingId);
      if (res.isFailure) return;
      if (mounted) {
        setState(() {
          _bookmarkIdByPassageId =
              Map<String, String>.from(_bookmarkIdByPassageId)..remove(key);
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
    final res = await port.saveBookmark(bookmark);
    if (res.isFailure) return;
    if (mounted) {
      setState(() {
        _bookmarkIdByPassageId =
            Map<String, String>.from(_bookmarkIdByPassageId)
              ..[key] = bookmark.bookmarkId;
      });
    }
    widget.onVaultChanged?.call();
    _showSnack('Kaydedilenlere eklendi.');
  }

  void _handleHistoryVaultChanged() {
    unawaited(_refreshVaultBookmarkState());
    widget.onVaultChanged?.call();
  }

  void _consumePendingPrompt() {
    final listenable = widget.pendingPromptListenable;
    final pending = listenable?.value?.trim();
    if (pending == null || pending.isEmpty) return;

    if (listenable is ValueNotifier<String?>) {
      listenable.value = null;
    }

    _startFreshAndSubmit(pending);
  }

  Future<void> _loadHardwareTelemetry() async {
    final port = widget.telemetryPort;
    if (port == null) return;
    final snap = await port.readTelemetry();
    if (!mounted) return;
    setState(() {
      _deviceStatus = snap.toRuntimeStatus(
        isLocalModelInstalled: widget.initialLocalModelInstalled,
      );
    });
  }

  DeviceRuntimeStatus get _effectiveDeviceStatus {
    final cloudReady =
        widget.aiProviderController?.value.isCloudActiveAndReady == true ||
            widget.isCloudProxyConfigured;
    if (cloudReady) {
      return const DeviceRuntimeStatus(
        tier: DeviceCapabilityTier.tier12GbExtendedLlm,
        isLocalModelInstalled: true,
      );
    }
    return _deviceStatus;
  }

  void _cancelVoiceTimers() {
    _voiceElapsedTimer?.cancel();
    _voiceElapsedTimer = null;
    _voiceAutoDismissTimer?.cancel();
    _voiceAutoDismissTimer = null;
  }

  void _startVoiceElapsedTimer(int sessionId) {
    _voiceElapsedTimer?.cancel();
    _voiceElapsedSeconds = 0;
    _voiceElapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted ||
          sessionId != _voiceUiSessionId ||
          !_isListeningVoice) {
        _voiceElapsedTimer?.cancel();
        _voiceElapsedTimer = null;
        return;
      }
      setState(() => _voiceElapsedSeconds++);
    });
  }

  void _scheduleVoiceAutoDismiss(int sessionId) {
    _voiceAutoDismissTimer?.cancel();
    _voiceAutoDismissTimer = Timer(const Duration(milliseconds: 2800), () {
      if (!mounted || sessionId != _voiceUiSessionId) return;
      if (_voicePhase == VoiceInputPhase.completed) {
        setState(() {
          _voicePhase = VoiceInputPhase.idle;
          _voiceStatusMessage = null;
        });
      }
    });
  }

  static String _formatVoiceElapsed(int totalSeconds) {
    final mins = totalSeconds ~/ 60;
    final secs = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  void _openSettingsSafely() {
    if (_isListeningVoice || _voiceStatusMessage != null) {
      unawaited(_stopVoiceInput(clearStatus: true));
    }
    widget.onOpenSettings?.call();
  }

  void _openReaderSafely({
    required String workId,
    PassageId? initialPassageId,
    String? langCode,
  }) {
    if (_isListeningVoice || _voiceStatusMessage != null) {
      unawaited(_stopVoiceInput(clearStatus: true));
    }
    widget.onOpenReader(
      workId: workId,
      initialPassageId: initialPassageId,
      langCode: langCode,
    );
  }

  Future<void> _stopVoiceInput({
    bool clearStatus = true,
    bool revertText = false,
  }) async {
    _voiceUiSessionId++;
    _cancelVoiceTimers();
    if (mounted) {
      setState(() {
        _voicePhase = VoiceInputPhase.idle;
        _voiceSoundLevel = 0.0;
        _voiceElapsedSeconds = 0;
        if (clearStatus) {
          _voiceStatusMessage = null;
        }
        if (revertText) {
          _inputController.text = _voiceBasePrefix;
          _inputController.selection = TextSelection.fromPosition(
            TextPosition(offset: _inputController.text.length),
          );
        }
      });
    }
    try {
      await widget.speechInputPort?.stopListening();
    } catch (_) {}
  }

  Future<void> _toggleVoiceInput() async {
    _dismissKeyboard();
    final speech = widget.speechInputPort;
    if (speech == null) return;

    if (_isListeningVoice) {
      await _stopVoiceInput(clearStatus: true, revertText: false);
      return;
    }

    final mySession = ++_voiceUiSessionId;
    unawaited(widget.bubbleTtsController?.pause());
    _cancelVoiceTimers();
    _voiceBasePrefix = _inputController.text.trimRight();
    var receivedTypedPhase = false;

    setState(() {
      _voicePhase = VoiceInputPhase.starting;
      _voiceSoundLevel = 0.0;
      _voiceElapsedSeconds = 0;
      _voiceStatusMessage = 'Cihaz içi mikrofon başlatılıyor...';
    });

    final err = await speech.startTurkishOnDeviceListening(
      onTranscript: (text) {
        if (!mounted || mySession != _voiceUiSessionId) return;
        final combined =
            _voiceBasePrefix.isEmpty ? text : '$_voiceBasePrefix $text';
        setState(() {
          _inputController.text = combined;
          _inputController.selection = TextSelection.fromPosition(
            TextPosition(offset: _inputController.text.length),
          );
        });
      },
      onPhaseChanged: (phase, message) {
        if (!mounted || mySession != _voiceUiSessionId) return;
        receivedTypedPhase = true;
        if (phase == VoiceInputPhase.listening) {
          if (_voiceElapsedTimer == null) {
            _startVoiceElapsedTimer(mySession);
          }
        } else if (phase != VoiceInputPhase.starting) {
          _voiceElapsedTimer?.cancel();
          _voiceElapsedTimer = null;
        }
        setState(() {
          _voicePhase = phase;
          _voiceStatusMessage =
              phase == VoiceInputPhase.idle ? null : message;
          if (phase != VoiceInputPhase.listening) {
            _voiceSoundLevel = 0.0;
          }
        });
        if (phase == VoiceInputPhase.completed) {
          _scheduleVoiceAutoDismiss(mySession);
        }
      },
      onSoundLevel: (level) {
        if (!mounted ||
            mySession != _voiceUiSessionId ||
            _voicePhase != VoiceInputPhase.listening) {
          return;
        }
        if ((level - _voiceSoundLevel).abs() >= 0.04) {
          setState(() => _voiceSoundLevel = level);
        }
      },
      onStatus: (status) {
        if (!mounted || mySession != _voiceUiSessionId || receivedTypedPhase) {
          return;
        }
        final stillListening = speech.isListening;
        if (stillListening) {
          if (_voiceElapsedTimer == null) {
            _startVoiceElapsedTimer(mySession);
          }
          setState(() {
            _voicePhase = VoiceInputPhase.listening;
            _voiceStatusMessage = status;
          });
        } else {
          _voiceElapsedTimer?.cancel();
          _voiceElapsedTimer = null;
          final lower = status.toLowerCase();
          final nextPhase = lower.contains('tamamlandı')
              ? VoiceInputPhase.completed
              : lower.contains('kapatıldı') && !lower.contains('algılanmadı')
                  ? VoiceInputPhase.idle
                  : VoiceInputPhase.error;
          setState(() {
            _voicePhase = nextPhase;
            _voiceSoundLevel = 0.0;
            _voiceStatusMessage =
                nextPhase == VoiceInputPhase.idle ? null : status;
          });
          if (nextPhase == VoiceInputPhase.completed) {
            _scheduleVoiceAutoDismiss(mySession);
          }
        }
      },
    );

    if (mySession != _voiceUiSessionId) {
      try {
        await speech.stopListening();
      } catch (_) {}
      return;
    }

    if (!mounted) return;
    if (err != null) {
      _cancelVoiceTimers();
      setState(() {
        _voicePhase = VoiceInputPhase.error;
        _voiceSoundLevel = 0.0;
        _voiceStatusMessage = err;
      });
    }
  }

  bool get _hasGroundedHistory => _turns.any(
        (t) =>
            t.answer is VerifiedBridgeAnswer ||
            t.answer is EditorCardOnlyAnswer,
      );

  Future<void> _refreshRecentSessions() async {
    final port = widget.chatHistoryPort;
    if (port == null) return;
    final res = await port.listChatSessions(limit: 3);
    if (!mounted) return;
    setState(() {
      _recentSessions = res is Success<List<ChatSessionSummary>, DomainFailure>
          ? res.value
          : const <ChatSessionSummary>[];
    });
  }

  Future<void> _openHistorySheet({bool focusSearch = false}) async {
    final port = widget.chatHistoryPort;
    if (port == null) return;
    _dismissKeyboard();
    if (_isListeningVoice || _voiceStatusMessage != null) {
      await _stopVoiceInput(clearStatus: true);
    }
    if (!mounted) return;
    final result = await showChatHistorySheet(
      context: context,
      chatHistoryPort: port,
      vaultPort: widget.vaultPort,
      activeSessionId: _activeSessionId,
      initialFocusSearch: focusSearch,
      onSessionsChanged: _refreshRecentSessions,
      onVaultChanged: _handleHistoryVaultChanged,
      onSessionDeleted: (deletedId) {
        if (deletedId == _activeSessionId) {
          _resetChat();
        } else {
          _refreshRecentSessions();
        }
      },
    );
    if (!mounted || result == null) return;
    switch (result) {
      case ChatHistoryNewChat():
        _resetChat();
      case ChatHistoryOpenSession(:final sessionId, :final targetTurnIndex):
        await _restoreSession(sessionId, targetTurnIndex: targetTurnIndex);
    }
  }

  Future<void> _persistAnsweredTurn({
    required int turnIndex,
    required String question,
    required GroundedAnswer answer,
    required GuidanceState state,
  }) async {
    final port = widget.chatHistoryPort;
    if (port == null) return;

    final now = DateTime.now().toUtc();
    final sessionId = _activeSessionId ??
        'chat-${now.microsecondsSinceEpoch}-${question.hashCode.abs()}';
    final createdAt = _activeSessionCreatedAtUtc ?? now;
    final sessionTitle = _activeSessionTitle ?? _deriveSessionTitle(question);

    _activeSessionId = sessionId;
    _activeSessionCreatedAtUtc = createdAt;
    _activeSessionTitle = sessionTitle;

    await port.upsertChatSession(
      sessionId: sessionId,
      title: sessionTitle,
      createdAtUtc: createdAt,
      updatedAtUtc: now,
    );

    final citedIds = _extractCitations(answer)
        .map((c) => c.passage.id)
        .toList(growable: false);
    final (answerKind, replyText) = _serializeAnswerForStorage(answer);

    await port.saveChatTurn(
      StoredChatTurn(
        turnId: '$sessionId-turn-$turnIndex',
        sessionId: sessionId,
        turnIndex: turnIndex,
        questionText: question,
        replyText: replyText,
        answerKind: answerKind,
        citedPassageIds: citedIds,
        anchorThemeCodes: state.anchorThemeCodes,
        anchorUserText: state.anchorUserText,
        shownPassageIds: state.shownPassageIds,
        shownCardIds: state.shownCardIds,
        continuationPivotPassageId: state.continuationPivotPassageId,
        createdAtUtc: now,
      ),
    );
    await _refreshRecentSessions();
  }

  Future<void> _restoreSession(
    String sessionId, {
    int? targetTurnIndex,
  }) async {
    final port = widget.chatHistoryPort;
    if (port == null) return;

    final loadedRes = await port.loadChatSession(sessionId);
    if (!mounted ||
        loadedRes is! Success<StoredChatSession?, DomainFailure> ||
        loadedRes.value == null) {
      return;
    }
    final stored = loadedRes.value!;

    // Batch-resolve all cited passages from the local corpus DB so source chips work live.
    final allIds = <String, PassageId>{};
    for (final turn in stored.turns) {
      for (final pid in turn.citedPassageIds) {
        allIds[pid.value] = pid;
      }
    }
    final passageById = <String, Passage>{};
    if (allIds.isNotEmpty && widget.corpusReadPort != null) {
      final pRes = await widget.corpusReadPort!.getPassagesByIds(
        allIds.values.toList(growable: false),
      );
      if (pRes is Success<List<Passage>, DomainFailure>) {
        for (final p in pRes.value) {
          passageById[p.id.value] = p;
        }
      }
    }
    if (!mounted) return;

    final restoredTurns = stored.turns
        .map(
          (t) => _GuidanceTurn(
            question: t.questionText,
            answer: _reconstructAnswer(t, passageById),
            storedTurnIndex: t.turnIndex,
          ),
        )
        .toList(growable: false);

    setState(() {
      _activeSessionId = stored.summary.sessionId;
      _activeSessionCreatedAtUtc = stored.summary.createdAtUtc;
      _activeSessionTitle = stored.summary.title;
      _turns
        ..clear()
        ..addAll(restoredTurns);
      _queuedPrompts.clear();
      _expandedSourceTurns.clear();
      _turnKeys.clear();
      for (var i = 0; i < restoredTurns.length; i++) {
        _turnKeys[i] = GlobalKey();
      }
      _highlightedTurnIndex =
          targetTurnIndex != null && targetTurnIndex < restoredTurns.length
              ? targetTurnIndex
              : null;
      _inputController.clear();
    });

    final lastTurn = stored.turns.isNotEmpty ? stored.turns.last : null;
    context.read<GuidanceBloc>().add(
          GuidanceSessionRestored(
            anchorThemeCodes: lastTurn?.anchorThemeCodes ?? const <String>[],
            turnCount: stored.turns.length,
            anchorUserText: lastTurn?.anchorUserText,
            shownPassageIds: lastTurn?.shownPassageIds ?? const <PassageId>[],
            shownCardIds: lastTurn?.shownCardIds ?? const <String>[],
            continuationPivotPassageId: lastTurn?.continuationPivotPassageId,
          ),
        );

    final jumpIdx = _highlightedTurnIndex;
    if (jumpIdx != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ctx = _turnKeys[jumpIdx]?.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 280),
            alignment: 0.12,
          );
        } else {
          _scrollToBottom();
        }
      });
    } else {
      _scrollToBottom();
    }
  }

  static String _deriveSessionTitle(String question) {
    final clean = question.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.isEmpty) return 'Yeni Sohbet';
    return clean.length <= 56 ? clean : '${clean.substring(0, 56).trim()}…';
  }

  static String _stripCitationTags(String text) {
    return text
        .replaceAll(RegExp(r'\s*\[(?:TR|AR|EN|SYN)-[A-Z0-9-]+\]'), '')
        .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
        .trim();
  }

  static (String kind, String replyText) _serializeAnswerForStorage(
    GroundedAnswer answer,
  ) {
    switch (answer) {
      case VerifiedBridgeAnswer(
          :final companionReply,
          :final verifiedClaims,
          :final editorCards,
        ):
        final text = (companionReply != null && companionReply.trim().isNotEmpty)
            ? _stripCitationTags(companionReply)
            : verifiedClaims.isNotEmpty
                ? _stripCitationTags(
                    verifiedClaims.map((c) => c.text).join('\n\n'),
                  )
                : editorCards
                    .map((c) => '${c.titleTr}\n${c.summaryStrictTr}')
                    .join('\n\n');
        return ('verified_bridge', text);
      case EditorCardOnlyAnswer(:final editorCards):
        return (
          'editor_card_only',
          editorCards
              .map((c) => '${c.titleTr}\n${c.summaryStrictTr}')
              .join('\n\n'),
        );
      case AbstentionAnswer(:final message):
        return ('abstention', message);
      case CrisisRedirectAnswer(:final message):
        return ('crisis', message);
      case MedicalRedirectAnswer(:final message):
        return ('medical', message);
      case ScopeBoundaryAnswer(:final message):
        return ('scope', message);
    }
  }

  static GroundedAnswer _reconstructAnswer(
    StoredChatTurn turn,
    Map<String, Passage> passageById,
  ) {
    final citations = turn.citedPassageIds
        .map((id) => passageById[id.value])
        .whereType<Passage>()
        .map((p) => VerifiedCitation(passage: p, retrievalScore: 1.0))
        .toList(growable: false);

    switch (turn.answerKind) {
      case 'verified_bridge':
        return VerifiedBridgeAnswer(
          detectedThemeCodes: turn.anchorThemeCodes,
          verifiedCitations: citations,
          verifiedClaims: const <VerifiedClaim>[],
          editorCards: const <VerifiedBridgeCard>[],
          companionReply: turn.replyText,
        );
      case 'editor_card_only':
        return VerifiedBridgeAnswer(
          detectedThemeCodes: turn.anchorThemeCodes,
          verifiedCitations: citations,
          verifiedClaims: const <VerifiedClaim>[],
          editorCards: const <VerifiedBridgeCard>[],
          companionReply:
              turn.replyText.trim().isNotEmpty ? turn.replyText : null,
        );
      case 'crisis':
        return CrisisRedirectAnswer(
          message: turn.replyText,
          offlineHelpGuidance: '',
        );
      case 'medical':
        return MedicalRedirectAnswer(
          message: turn.replyText,
          allowOptionalSpiritualReading: true,
        );
      case 'scope':
        return ScopeBoundaryAnswer(
          category: SafetyCategory.outOfScope,
          message: turn.replyText,
        );
      default:
        return AbstentionAnswer(message: turn.replyText);
    }
  }

  bool _isDuplicateTap(String trimmed, {bool fromQuickAction = false}) {
    final now = DateTime.now();
    final recentDispatch = _lastDispatchedAt != null &&
        now.difference(_lastDispatchedAt!) < const Duration(milliseconds: 1200);
    if (_hasPendingTurn && _turns.last.question.trim() == trimmed) {
      if (fromQuickAction ||
          (_lastDispatchedAt != null &&
              now.difference(_lastDispatchedAt!) <
                  const Duration(milliseconds: 1500))) {
        return true;
      }
    }
    if (recentDispatch && _lastDispatchedText == trimmed) {
      return true;
    }
    if (fromQuickAction &&
        _queuedPrompts.isNotEmpty &&
        _queuedPrompts.last.text == trimmed) {
      return true;
    }
    return false;
  }

  void _startFreshAndSubmit(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (_isDuplicateTap(trimmed, fromQuickAction: true)) return;

    _dismissKeyboard();
    unawaited(widget.bubbleTtsController?.stop());
    final hadVoiceActivity = _isListeningVoice ||
        (widget.speechInputPort?.isListening ?? false) ||
        _voiceStatusMessage != null;
    if (hadVoiceActivity) {
      _voiceUiSessionId++;
      _cancelVoiceTimers();
      widget.speechInputPort?.stopListening();
    }
    _lastDispatchedText = trimmed;
    _lastDispatchedAt = DateTime.now();
    setState(() {
      if (hadVoiceActivity) {
        _voicePhase = VoiceInputPhase.idle;
        _voiceSoundLevel = 0.0;
        _voiceElapsedSeconds = 0;
        _voiceStatusMessage = null;
      }
      _activeSessionId = null;
      _activeSessionCreatedAtUtc = null;
      _activeSessionTitle = null;
      _highlightedTurnIndex = null;
      _turnKeys.clear();
      _queuedPrompts.clear();
      _turns
        ..clear()
        ..add(_GuidanceTurn(question: trimmed, isPending: true));
      _expandedSourceTurns.clear();
      _inputController.clear();
    });

    context.read<GuidanceBloc>().add(
          NarrativeSubmitted(
            userText: trimmed,
            deviceStatus: _effectiveDeviceStatus,
            speedProfile: _currentSpeedProfile,
          ),
        );
    _scrollToBottom();
  }

  void _submitMessage([
    String? overrideText,
    FollowUpIntent? explicitIntent,
    bool fromQuickAction = false,
  ]) {
    final text = (overrideText ?? _inputController.text).trim();
    final hadVoiceActivity = _isListeningVoice ||
        (widget.speechInputPort?.isListening ?? false) ||
        _voiceStatusMessage != null;
    if (text.isEmpty) {
      _dismissKeyboard();
      if (hadVoiceActivity) {
        unawaited(_stopVoiceInput(clearStatus: true));
      }
      return;
    }

    if (_isDuplicateTap(text, fromQuickAction: fromQuickAction)) {
      _dismissKeyboard();
      return;
    }

    _dismissKeyboard();
    if (hadVoiceActivity) {
      _voiceUiSessionId++;
      _cancelVoiceTimers();
      widget.speechInputPort?.stopListening();
    }

    final bloc = context.read<GuidanceBloc>();
    final isBusy = _hasPendingTurn || bloc.state is GuidanceProcessing;
    if (isBusy) {
      setState(() {
        if (hadVoiceActivity) {
          _voicePhase = VoiceInputPhase.idle;
          _voiceSoundLevel = 0.0;
          _voiceElapsedSeconds = 0;
          _voiceStatusMessage = null;
        }
        if (_queuedPrompts.isEmpty || _queuedPrompts.last.text != text) {
          _queuedPrompts.add(
            _QueuedPrompt(
              id: ++_nextQueueId,
              text: text,
              explicitIntent: explicitIntent,
            ),
          );
        }
        if (overrideText == null) {
          _inputController.clear();
        }
      });
      return;
    }

    _dispatchPromptNow(
      text,
      explicitIntent: explicitIntent,
      clearVoiceUi: hadVoiceActivity,
      clearInput: overrideText == null,
    );
  }

  void _dispatchPromptNow(
    String text, {
    FollowUpIntent? explicitIntent,
    bool interruptPending = false,
    bool clearVoiceUi = false,
    bool clearInput = false,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _lastDispatchedText = trimmed;
    _lastDispatchedAt = DateTime.now();

    final useFollowUp = explicitIntent != null || _hasGroundedHistory;
    setState(() {
      if (clearVoiceUi) {
        _voicePhase = VoiceInputPhase.idle;
        _voiceSoundLevel = 0.0;
        _voiceElapsedSeconds = 0;
        _voiceStatusMessage = null;
      }
      if (interruptPending) {
        for (var i = 0; i < _turns.length; i++) {
          if (_turns[i].isPending) {
            _turns[i] = _turns[i].copyWith(
              isPending: false,
              isInterrupted: true,
            );
          }
        }
      }
      _turns.add(_GuidanceTurn(question: trimmed, isPending: true));
      if (clearInput) {
        _inputController.clear();
      }
    });

    final bloc = context.read<GuidanceBloc>();
    if (useFollowUp) {
      bloc.add(
        FollowUpSubmitted(
          followUpText: trimmed,
          deviceStatus: _effectiveDeviceStatus,
          explicitIntent: explicitIntent,
          speedProfile: _currentSpeedProfile,
        ),
      );
    } else {
      bloc.add(
        NarrativeSubmitted(
          userText: trimmed,
          deviceStatus: _effectiveDeviceStatus,
          speedProfile: _currentSpeedProfile,
        ),
      );
    }
    _scrollToBottom();
  }

  void _drainNextQueuedPrompt() {
    if (!mounted || _hasPendingTurn || _queuedPrompts.isEmpty) return;
    final next = _queuedPrompts.removeAt(0);
    setState(() {});
    _dispatchPromptNow(next.text, explicitIntent: next.explicitIntent);
  }

  void _sendQueuedPromptImmediately() {
    if (_queuedPrompts.isEmpty) return;
    final next = _queuedPrompts.removeAt(0);
    _dispatchPromptNow(
      next.text,
      explicitIntent: next.explicitIntent,
      interruptPending: true,
    );
  }

  void _editQueuedPrompt() {
    if (_queuedPrompts.isEmpty) return;
    final next = _queuedPrompts.removeAt(0);
    setState(() {
      _inputController.text = next.text;
      _inputController.selection = TextSelection.collapsed(
        offset: next.text.length,
      );
    });
    _inputFocusNode.requestFocus();
  }

  void _cancelQueuedPrompt() {
    if (_queuedPrompts.isEmpty) return;
    setState(() => _queuedPrompts.removeAt(0));
  }

  void _resetChat() {
    _dismissKeyboard();
    unawaited(widget.bubbleTtsController?.stop());
    _voiceUiSessionId++;
    _cancelVoiceTimers();
    widget.speechInputPort?.stopListening();
    setState(() {
      _activeSessionId = null;
      _activeSessionCreatedAtUtc = null;
      _activeSessionTitle = null;
      _highlightedTurnIndex = null;
      _turnKeys.clear();
      _turns.clear();
      _queuedPrompts.clear();
      _expandedSourceTurns.clear();
      _inputController.clear();
      _voicePhase = VoiceInputPhase.idle;
      _voiceSoundLevel = 0.0;
      _voiceElapsedSeconds = 0;
      _voiceStatusMessage = null;
    });
    context.read<GuidanceBloc>().add(const GuidanceSessionCleared());
    _refreshRecentSessions();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
      );
    });
  }

  void _scrollToBottomIfNearEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (position.maxScrollExtent - position.pixels <= 160) {
        _scrollController.jumpTo(position.maxScrollExtent);
      }
    });
  }

  void _handleBlocState(BuildContext context, GuidanceState state) {
    switch (state) {
      case GuidanceIdle():
        if (_turns.isNotEmpty || _queuedPrompts.isNotEmpty) {
          setState(() {
            _activeSessionId = null;
            _activeSessionCreatedAtUtc = null;
            _activeSessionTitle = null;
            _highlightedTurnIndex = null;
            _turnKeys.clear();
            _turns.clear();
            _queuedPrompts.clear();
            _expandedSourceTurns.clear();
          });
        }
      case GuidanceRestored():
        break;
      case GuidanceProcessing(:final streamingReply):
        if (streamingReply.isNotEmpty) {
          _scrollToBottomIfNearEnd();
        }
      case GuidanceAnswered(:final answer):
        final providerFailureNotice = _resolveProviderFailureNotice(answer);
        late int resolvedTurnIndex;
        late String resolvedQuestion;
        setState(() {
          if (_turns.isNotEmpty && _turns.last.isPending) {
            resolvedTurnIndex = _turns.length - 1;
            resolvedQuestion = _turns[resolvedTurnIndex].question;
            if (widget.chatHistoryPort != null && _activeSessionId == null) {
              final now = DateTime.now().toUtc();
              _activeSessionId =
                  'chat-${now.microsecondsSinceEpoch}-${resolvedQuestion.hashCode.abs()}';
              _activeSessionCreatedAtUtc = now;
              _activeSessionTitle = _deriveSessionTitle(resolvedQuestion);
            }
            _turns[resolvedTurnIndex] = _turns.last.copyWith(
              answer: answer,
              providerFailureNotice: providerFailureNotice,
              isPending: false,
              storedTurnIndex: resolvedTurnIndex,
            );
          } else {
            resolvedTurnIndex = _turns.length;
            resolvedQuestion = '';
            if (widget.chatHistoryPort != null && _activeSessionId == null) {
              final now = DateTime.now().toUtc();
              _activeSessionId =
                  'chat-${now.microsecondsSinceEpoch}-${resolvedQuestion.hashCode.abs()}';
              _activeSessionCreatedAtUtc = now;
              _activeSessionTitle = _deriveSessionTitle(resolvedQuestion);
            }
            _turns.add(
              _GuidanceTurn(
                question: '',
                answer: answer,
                providerFailureNotice: providerFailureNotice,
                storedTurnIndex: resolvedTurnIndex,
              ),
            );
          }
          // When there is no companion reply or editor card (e.g. pure offline fallback),
          // open sources automatically so the user immediately sees the passages.
          final hasBubbleProse = switch (answer) {
            VerifiedBridgeAnswer(:final companionReply, :final verifiedClaims, :final editorCards) =>
              (companionReply != null && companionReply.isNotEmpty) ||
                  verifiedClaims.isNotEmpty ||
                  editorCards.isNotEmpty,
            EditorCardOnlyAnswer(:final editorCards) => editorCards.isNotEmpty,
            _ => true,
          };
          final isCuratedSelection = switch (answer) {
            VerifiedBridgeAnswer(:final responseArchetype) =>
              responseArchetype == QueryResponseArchetype.curatedSelection,
            EditorCardOnlyAnswer(:final responseArchetype) =>
              responseArchetype == QueryResponseArchetype.curatedSelection,
            _ => false,
          };
          if (!hasBubbleProse || isCuratedSelection) {
            _expandedSourceTurns.add(resolvedTurnIndex);
          }
        });
        _persistAnsweredTurn(
          turnIndex: resolvedTurnIndex,
          question: resolvedQuestion,
          answer: answer,
          state: state,
        );
        _scrollToBottom();
        if (_expandedSourceTurns.contains(resolvedTurnIndex)) {
          final citations = _extractCitations(answer);
          if (citations.isNotEmpty) {
            _explainExpandedCitations(citations, answer: answer);
          }
        }
        if (_queuedPrompts.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _drainNextQueuedPrompt();
          });
        }
      case GuidanceError(:final message):
        setState(() {
          if (_turns.isNotEmpty && _turns.last.isPending) {
            _turns[_turns.length - 1] = _turns.last.copyWith(
              error: message,
              isPending: false,
            );
          } else {
            _turns.add(_GuidanceTurn(question: '', error: message));
          }
        });
        _scrollToBottom();
        if (_queuedPrompts.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _drainNextQueuedPrompt();
          });
        }
    }
  }

  String? _resolveProviderFailureNotice(GroundedAnswer answer) {
    if (answer is! EditorCardOnlyAnswer ||
        answer.degradationReason != 'circuit_breaker_safe_source_mode') {
      return null;
    }
    final cfg = widget.aiProviderController?.value;
    if (cfg == null || !cfg.isCloudActiveAndReady) return null;
    final providerName = switch (cfg.mode) {
      AiProviderMode.byokApiKey =>
        AiProviderSettings.vendorDisplayName(cfg.byokVendor),
      AiProviderMode.chatGptOAuth => 'ChatGPT',
      AiProviderMode.localOnDevice => '',
    };
    if (providerName.isEmpty) return null;
    final rawDetail = widget.lastInferenceFailureProvider?.call()?.trim() ?? '';
    if (rawDetail.isNotEmpty) {
      return '$providerName bağlantısı kurulamadı ($rawDetail). Bu yanıt yalnızca doğrulanmış yerel kaynaklarla gösterildi.';
    }
    return '$providerName bağlantısı kurulamadı; bu yanıt yalnızca doğrulanmış yerel kaynaklarla gösterildi. Ayarlar\'dan anahtarını ve bağlantını test edebilirsin.';
  }

  List<VerifiedCitation> _extractCitations(GroundedAnswer answer) {
    return switch (answer) {
      VerifiedBridgeAnswer(:final verifiedCitations) => verifiedCitations,
      EditorCardOnlyAnswer(:final verifiedCitations) => verifiedCitations,
      _ => const <VerifiedCitation>[],
    };
  }

  void _toggleSourcesDrawer(int turnIndex, GroundedAnswer answer) {
    final willExpand = !_expandedSourceTurns.contains(turnIndex);
    setState(() {
      if (willExpand) {
        _expandedSourceTurns.add(turnIndex);
      } else {
        _expandedSourceTurns.remove(turnIndex);
      }
    });
    if (willExpand) {
      final citations = _extractCitations(answer);
      if (citations.isNotEmpty) {
        _explainExpandedCitations(citations, answer: answer);
      }
    }
  }

  Future<void> _explainExpandedCitations(
    List<VerifiedCitation> citations, {
    GroundedAnswer? answer,
  }) async {
    final explainer = widget.explainer;
    if (explainer == null) return;

    final prefilledByPassageId = <String, String>{};
    if (answer case VerifiedBridgeAnswer(
      :final verifiedClaims,
      :final companionReply,
    ) when companionReply == null) {
      for (final claim in verifiedClaims) {
        if (claim.citedPassageIds.length == 1) {
          prefilledByPassageId.putIfAbsent(
            claim.citedPassageIds.first.value,
            () => claim.text,
          );
        }
      }
    }

    for (final citation in citations) {
      final pid = citation.passage.id.value;
      final prefilled = prefilledByPassageId[pid];
      if (prefilled != null) {
        if (!mounted) return;
        final result = await explainer.explainWithPrefilledSummary(
          citation.passage,
          prefilled,
        );
        if (!mounted) return;
        setState(() => _explanations[pid] = result);
      }
    }

    final useAi = _effectiveDeviceStatus.canRunLocalLlm;
    final remaining = citations
        .where((c) => !prefilledByPassageId.containsKey(c.passage.id.value))
        .toList(growable: false);
    if (remaining.isEmpty) return;

    final autoCount = useAi
        ? (remaining.length < 2 ? remaining.length : 2)
        : remaining.length;

    for (var i = 0; i < autoCount; i++) {
      if (!mounted) return;
      await _loadExplanationForPassage(remaining[i].passage);
    }
  }

  Future<void> _loadExplanationForPassage(
    Passage passage, {
    bool forceRefresh = false,
  }) async {
    final explainer = widget.explainer;
    if (explainer == null) return;

    final idKey = passage.id.value;
    final useAi = _effectiveDeviceStatus.canRunLocalLlm;
    if (!forceRefresh) {
      final cached = _explanations[idKey] ?? explainer.peekCached(passage.id);
      if (cached != null && (cached.isFromLocalAi || !useAi)) {
        if (_explanations[idKey] == null && mounted) {
          setState(() => _explanations[idKey] = cached);
        }
        return;
      }
    }

    if (_loadingExplanations.contains(idKey)) return;

    if (mounted) {
      setState(() => _loadingExplanations.add(idKey));
    }

    final result = await explainer.explainPassage(
      passage,
      useLocalAi: useAi,
      forceRefresh: forceRefresh,
    );

    if (!mounted) return;
    setState(() {
      _loadingExplanations.remove(idKey);
      _explanations[idKey] = result;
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
    return BlocConsumer<GuidanceBloc, GuidanceState>(
      listener: _handleBlocState,
      builder: (context, state) {
        final isProcessing = state is GuidanceProcessing;
        final streamingReply =
            state is GuidanceProcessing ? state.streamingReply : '';
        return CalmContentFrame(
          child: Column(
            children: <Widget>[
              _buildHeader(context, theme),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _dismissKeyboard,
                  child: _turns.isEmpty
                      ? _buildEmptyState(context, theme)
                      : _buildConversationList(
                          context,
                          theme,
                          isProcessing: isProcessing,
                          streamingReply: streamingReply,
                        ),
                ),
              ),
              _buildBottomComposer(context, theme, isProcessing: isProcessing),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, ThemeData theme) {
    final layout = AppResponsive.of(context);
    final provider = widget.aiProviderController?.value;
    final subtitle = (provider?.mode == AiProviderMode.localOnDevice &&
            !widget.initialLocalModelInstalled &&
            widget.isCloudProxyConfigured)
        ? 'NurAI Bulut hazır · Yalnızca doğrulanmış Risale kaynaklarıyla'
        : provider?.statusSubtitleTr ??
            '%100 cihaz içi · Yalnızca doğrulanmış Risale-i Nur kaynakları';
    final isCompactWidth = layout.isCompact;
    final showSubtitle = !(layout.isKeyboardVisible && layout.isShortViewport);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _dismissKeyboard,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          layout.horizontalPadding,
          layout.isShortViewport ? 4 : (isCompactWidth ? 8 : 12),
          layout.isExtraCompact ? 6 : 12,
          layout.isShortViewport ? 4 : (isCompactWidth ? 6 : 8),
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Risale-i Nur Sohbeti',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: (layout.isExtraCompact
                            ? theme.textTheme.titleMedium
                            : isCompactWidth
                                ? theme.textTheme.titleLarge
                                : theme.textTheme.headlineSmall)
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (showSubtitle) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      key: const Key('guidance_provider_status_subtitle'),
                      maxLines: isCompactWidth ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.vaultPort != null &&
                widget.chatHistoryPort != null &&
                _activeSessionId != null &&
                _turns.any((t) => t.answer != null))
              BookmarkToggleButton(
                key: const Key('guidance_bookmark_session_button'),
                isSaved: _savedChatSessionIds.contains(_activeSessionId),
                unsavedTooltip: 'Sohbeti Kaydet',
                savedTooltip: 'Sohbeti Kayıttan Kaldır',
                visualDensity: VisualDensity.compact,
                iconSize: layout.isExtraCompact ? 20 : 21,
                constraints: isCompactWidth
                    ? const BoxConstraints(minWidth: 32, minHeight: 32)
                    : null,
                padding: isCompactWidth ? EdgeInsets.zero : null,
                onPressed: () => _toggleSaveSession(_activeSessionId!),
              ),
            if (widget.chatHistoryPort != null) ...<Widget>[
              IconButton(
                key: const Key('guidance_search_history_button'),
                tooltip: 'Tüm Sohbetlerde Ara',
                visualDensity: VisualDensity.compact,
                constraints: isCompactWidth
                    ? const BoxConstraints(minWidth: 32, minHeight: 32)
                    : null,
                padding: isCompactWidth ? EdgeInsets.zero : null,
                onPressed: () => _openHistorySheet(focusSearch: true),
                icon: Icon(
                  Icons.search_rounded,
                  size: layout.isExtraCompact ? 20 : 21,
                ),
              ),
              IconButton(
                key: const Key('guidance_history_button'),
                tooltip: 'Eski Sohbetler',
                visualDensity: VisualDensity.compact,
                constraints: isCompactWidth
                    ? const BoxConstraints(minWidth: 32, minHeight: 32)
                    : null,
                padding: isCompactWidth ? EdgeInsets.zero : null,
                onPressed: () => _openHistorySheet(),
                icon: Icon(
                  Icons.history_rounded,
                  size: layout.isExtraCompact ? 20 : 21,
                ),
              ),
            ],
            if (_turns.isNotEmpty && _showQuickChatGptConnect)
              layout.size.width < 420
                  ? IconButton.filledTonal(
                      key: const Key('guidance_header_connect_chatgpt'),
                      tooltip: 'ChatGPT ile Bağlan',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      padding: EdgeInsets.zero,
                      onPressed: _connectingChatGpt
                          ? null
                          : _connectChatGptDirectly,
                      icon: const Icon(Icons.login_rounded, size: 17),
                    )
                  : TextButton.icon(
                      key: const Key('guidance_header_connect_chatgpt'),
                      onPressed: _connectingChatGpt
                          ? null
                          : _connectChatGptDirectly,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                      icon: const Icon(Icons.login_rounded, size: 17),
                      label: Text(_connectingChatGpt ? '...' : 'Bağlan'),
                    ),
            if (_turns.isNotEmpty)
              layout.size.width < 420
                  ? IconButton(
                      key: const Key('guidance_new_chat_button'),
                      tooltip: 'Yeni Sohbet',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      padding: EdgeInsets.zero,
                      onPressed: _resetChat,
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                    )
                  : TextButton.icon(
                      key: const Key('guidance_new_chat_button'),
                      onPressed: _resetChat,
                      style: isCompactWidth
                          ? TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                            )
                          : null,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(isCompactWidth ? 'Yeni' : 'Yeni Sohbet'),
                    ),
            if (widget.onOpenSettings != null)
              IconButton(
                tooltip: 'Sohbet Motoru ve Ayarlar',
                visualDensity: VisualDensity.compact,
                constraints: isCompactWidth
                    ? const BoxConstraints(minWidth: 32, minHeight: 32)
                    : null,
                padding: isCompactWidth ? EdgeInsets.zero : null,
                onPressed: _openSettingsSafely,
                icon: Icon(
                  Icons.tune_rounded,
                  size: layout.isExtraCompact ? 20 : 21,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, ThemeData theme) {
    final layout = AppResponsive.of(context);
    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        layout.horizontalPadding,
        8,
        layout.horizontalPadding,
        16,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
        if (_showQuickChatGptConnect) ...<Widget>[
          Card(
            key: const Key('guidance_quick_connect_card'),
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.42),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: layout.isExtraCompact ? 12 : 14,
                vertical: layout.isExtraCompact ? 10 : 12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      FilledButton.icon(
                        key: const Key('guidance_connect_chatgpt_button'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: _connectingChatGpt
                            ? null
                            : _connectChatGptDirectly,
                        icon: _connectingChatGpt
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.login_rounded, size: 17),
                        label: Text(
                          _connectingChatGpt
                              ? 'Bağlanıyor...'
                              : 'ChatGPT ile Bağlan',
                        ),
                      ),
                      if (_connectingChatGpt)
                        TextButton(
                          key: const Key('guidance_cancel_chatgpt_button'),
                          onPressed: () =>
                              widget.chatGptOAuthService?.cancelPendingSignIn(),
                          child: const Text('Vazgeç'),
                        )
                      else if (widget.onOpenSettings != null)
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: _openSettingsSafely,
                          child: const Text('API Anahtarı'),
                        ),
                    ],
                  ),
                  if (_chatGptConnectStatus != null) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      _chatGptConnectStatus!,
                      key: const Key('guidance_connect_status_text'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: _chatGptConnectIsError
                            ? theme.colorScheme.error
                            : theme.colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        Card(
          child: Padding(
            padding: EdgeInsets.all(layout.cardPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    CircleAvatar(
                      radius: 16,
                      backgroundColor: theme.colorScheme.primaryContainer,
                      child: Icon(
                        Icons.auto_awesome_rounded,
                        color: theme.colorScheme.primary,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Hoş geldin, içini dökebilirsin',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Yaşadığın bir sıkıntıyı, kafanı kurcalayan bir duyguyu veya merak ettiğin bir kavramı '
                  'bir dostuna anlatır gibi yaz. Bediüzzaman Said Nursî Hazretleri\'nin doğrulanmış '
                  'Risale-i Nur metinlerine dayanarak seninle sade ve samimi bir dille paylaşayım; '
                  'dilediğin an altındaki kaynak pasajları da açıp inceleyebilirsin.',
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
                ),
              ],
            ),
          ),
        ),
        if (widget.chatHistoryPort != null &&
            _recentSessions.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  'Son Sohbetlerin',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
              TextButton.icon(
                key: const Key('guidance_view_all_chats_button'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _openHistorySheet(focusSearch: true),
                icon: const Icon(Icons.search_rounded, size: 16),
                label: const Text('Tümünü Gör / Ara'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ..._recentSessions.take(3).map(
                (session) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: Key('guidance_recent_chat_${session.sessionId}'),
                      onTap: () => _restoreSession(session.sessionId),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              Icons.history_rounded,
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    session.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (session
                                      .lastMessagePreview.isNotEmpty) ...<Widget>[
                                    const SizedBox(height: 2),
                                    Text(
                                      session.lastMessagePreview,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        color: theme.colorScheme.outline,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            Text(
                              '${session.turnCount}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.outline,
                              ),
                            ),
                            if (widget.vaultPort != null) ...<Widget>[
                              const SizedBox(width: 2),
                              BookmarkToggleButton(
                                key: Key(
                                  'guidance_recent_bookmark_${session.sessionId}',
                                ),
                                isSaved: _savedChatSessionIds
                                    .contains(session.sessionId),
                                iconSize: 18,
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                padding: EdgeInsets.zero,
                                unsavedTooltip: 'Sohbeti Kaydet',
                                savedTooltip: 'Sohbeti Kayıttan Kaldır',
                                onPressed: () =>
                                    _toggleSaveSession(session.sessionId),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
        ],
        const SizedBox(height: 12),
        Text(
          'Örnek sohbet başlangıçları',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: theme.colorScheme.outline,
          ),
        ),
        const SizedBox(height: 8),
        ..._examplePrompts.map(
          (example) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _submitMessage(example.prompt, null, true),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        example.icon,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              example.title,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              example.prompt,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.outline,
                              ),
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
            ),
          ),
        ),
        ],
      ),
    );
  }

  Widget _buildConversationList(
    BuildContext context,
    ThemeData theme, {
    required bool isProcessing,
    required String streamingReply,
  }) {
    final layout = AppResponsive.of(context);
    return ListView.separated(
      controller: _scrollController,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        layout.horizontalPadding,
        8,
        layout.horizontalPadding,
        20,
      ),
      itemCount: _turns.length,
      separatorBuilder: (_, __) => SizedBox(height: layout.sectionGap + 2),
      itemBuilder: (context, index) {
        final turn = _turns[index];
        final isLatestTurn = index == _turns.length - 1;
        final isHighlighted = _highlightedTurnIndex == index;
        final turnKey = _turnKeys.putIfAbsent(index, GlobalKey.new);
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: isHighlighted
              ? () => setState(() => _highlightedTurnIndex = null)
              : null,
          child: AnimatedContainer(
            key: turnKey,
            duration: const Duration(milliseconds: 240),
            padding: isHighlighted ? const EdgeInsets.all(8) : EdgeInsets.zero,
            decoration: isHighlighted
                ? BoxDecoration(
                    color: theme.colorScheme.primaryContainer
                        .withValues(alpha: 0.24),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: theme.colorScheme.primary.withValues(alpha: 0.45),
                      width: 1.5,
                    ),
                  )
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
            if (turn.question.isNotEmpty) ...<Widget>[
              LayoutBuilder(
                builder: (context, constraints) {
                  final maxBubbleWidth =
                      (constraints.maxWidth * 0.84).clamp(200.0, 620.0);
                  return Align(
                    alignment: Alignment.centerRight,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxBubbleWidth),
                      child: Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: layout.isExtraCompact ? 12 : 15,
                          vertical: layout.isExtraCompact ? 10 : 12,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: const BorderRadius.only(
                            topLeft: Radius.circular(18),
                            topRight: Radius.circular(18),
                            bottomLeft: Radius.circular(18),
                            bottomRight: Radius.circular(4),
                          ),
                        ),
                        child: Text(
                          turn.question,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onPrimaryContainer,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
            ],
            if (turn.isPending)
              if (isLatestTurn && streamingReply.trim().isNotEmpty)
                _buildStreamingAssistantBubble(
                  context,
                  theme,
                  streamingReply,
                )
              else
                Align(
                  alignment: Alignment.centerLeft,
                  child: Card(
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(4),
                        topRight: Radius.circular(18),
                        bottomLeft: Radius.circular(18),
                        bottomRight: Radius.circular(18),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 12),
                          Flexible(
                            child: Text(
                              'Senin için külliyattan bakıp yanıt hazırlıyorum...',
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
            else if (turn.isInterrupted)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: theme.colorScheme.outline,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'Yeni soru gönderildiği için bu yanıt beklenmedi.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else if (turn.error != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.error_outline_rounded,
                        color: theme.colorScheme.error,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text('Bir sorun oluştu: ${turn.error}'),
                      ),
                    ],
                  ),
                ),
              )
            else if (turn.answer != null)
              _buildAnswerView(
                context,
                theme,
                turn.answer!,
                turnIndex: index,
                providerFailureNotice: turn.providerFailureNotice,
                showQuickFollowUps: isLatestTurn && !isProcessing,
              ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildStreamingAssistantBubble(
    BuildContext context,
    ThemeData theme,
    String liveReply,
  ) {
    final cleaned = _stripCitationTags(liveReply);
    final paragraphs = cleaned
        .split(RegExp(r'\n\s*\n'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    final bodyStyle = theme.textTheme.bodyLarge?.copyWith(height: 1.66);

    return Card(
      key: const Key('streaming_companion_bubble'),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(4),
          topRight: Radius.circular(18),
          bottomLeft: Radius.circular(18),
          bottomRight: Radius.circular(18),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                CircleAvatar(
                  radius: 13,
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: Icon(
                    Icons.auto_awesome_rounded,
                    size: 15,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'NurAI',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer
                        .withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Yazıyor…',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (paragraphs.isEmpty)
              const _StreamingCursor()
            else
              _SmoothStreamingReplyView(
                targetText: cleaned,
                bodyStyle: bodyStyle,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildAnswerView(
    BuildContext context,
    ThemeData theme,
    GroundedAnswer answer, {
    required int turnIndex,
    String? providerFailureNotice,
    required bool showQuickFollowUps,
  }) {
    return switch (answer) {
      CrisisRedirectAnswer(:final message, :final offlineHelpGuidance) => Card(
          key: const Key('crisis_redirect_card'),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: theme.colorScheme.error.withValues(alpha: 0.45),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.emergency_rounded,
                      color: theme.colorScheme.error,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Acil Destek',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.error,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  offlineHelpGuidance,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
        ),
      MedicalRedirectAnswer(:final message) => Card(
          key: const Key('medical_redirect_card'),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: theme.colorScheme.error.withValues(alpha: 0.35),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.medical_services_outlined,
                      color: theme.colorScheme.error,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Sağlık Uyarısı',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.error,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
        ),
      ScopeBoundaryAnswer(:final message) => Card(
          key: const Key('scope_boundary_card'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.info_outline_rounded,
                      color: theme.colorScheme.secondary,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Kapsam Sınırı',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.secondary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
        ),
      AbstentionAnswer(:final message) => Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.search_off_rounded,
                      color: theme.colorScheme.outline,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Doğrudan Kaynak Bulunamadı',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
        ),
      VerifiedBridgeAnswer(
        :final verifiedCitations,
        :final verifiedClaims,
        :final editorCards,
        :final companionReply,
        :final boundaryNotice,
        :final responseIntent,
        :final responseArchetype,
      ) =>
        _buildCompanionChatTurn(
          context: context,
          theme: theme,
          answer: answer,
          turnIndex: turnIndex,
          boundaryNotice: boundaryNotice,
          companionReply: companionReply,
          claims: verifiedClaims,
          editorCards: editorCards,
          citations: verifiedCitations,
          responseIntent: responseIntent,
          responseArchetype: responseArchetype,
          showQuickFollowUps: showQuickFollowUps,
        ),
      EditorCardOnlyAnswer(
        :final verifiedCitations,
        :final editorCards,
        :final boundaryNotice,
        :final responseIntent,
        :final responseArchetype,
      ) =>
        _buildCompanionChatTurn(
          context: context,
          theme: theme,
          answer: answer,
          turnIndex: turnIndex,
          boundaryNotice: boundaryNotice,
          providerFailureNotice: providerFailureNotice,
          companionReply: null,
          claims: const <VerifiedClaim>[],
          editorCards: editorCards,
          citations: verifiedCitations,
          responseIntent: responseIntent,
          responseArchetype: responseArchetype,
          showQuickFollowUps: showQuickFollowUps,
        ),
    };
  }

  Widget _buildCompanionChatTurn({
    required BuildContext context,
    required ThemeData theme,
    required GroundedAnswer answer,
    required int turnIndex,
    required String? boundaryNotice,
    String? providerFailureNotice,
    required String? companionReply,
    required List<VerifiedClaim> claims,
    required List<VerifiedBridgeCard> editorCards,
    required List<VerifiedCitation> citations,
    required FollowUpIntent responseIntent,
    required QueryResponseArchetype responseArchetype,
    required bool showQuickFollowUps,
  }) {
    final isSourcesExpanded = _expandedSourceTurns.contains(turnIndex);
    final modeTag = switch (responseArchetype) {
      QueryResponseArchetype.curatedSelection =>
        'Seçki · ${citations.length} Pasaj',
      QueryResponseArchetype.chapterOrWorkStudy => 'Bölüm İncelemesi',
      QueryResponseArchetype.passageClarification => 'Açıklama · Sade Anlatım',
      QueryResponseArchetype.socialGreeting ||
      QueryResponseArchetype.everydayConversation =>
        null,
      _ => switch (responseIntent) {
          FollowUpIntent.elaborate => 'Devam · Derinleştirme',
          FollowUpIntent.moreSources => 'Farklı Kaynaklar',
          FollowUpIntent.simplify => 'Sade Anlatım',
          FollowUpIntent.standard => null,
        },
    };

    // Prepare warm readable paragraphs for the chat bubble, stripping any raw internal ID tags.
    final paragraphs = <String>[];
    if (companionReply != null && companionReply.trim().isNotEmpty) {
      final cleaned = companionReply
          .replaceAll(RegExp(r'\s*\[(?:TR|AR|EN|SYN)-[A-Z0-9-]+\]'), '')
          .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
          .trim();
      paragraphs.addAll(
        cleaned
            .split(RegExp(r'\n\s*\n'))
            .map((p) => p.trim())
            .where((p) => p.isNotEmpty),
      );
    } else if (claims.isNotEmpty) {
      for (final c in claims) {
        paragraphs.add(c.text.trim());
      }
    } else if (editorCards.isNotEmpty) {
      for (final card in editorCards) {
        paragraphs.add('${card.titleTr}\n${card.summaryStrictTr}');
      }
    } else if (citations.isNotEmpty) {
      paragraphs.add(
        'Bu konuda Bediüzzaman Said Nursî Hazretleri\'nin Risale-i Nur\'daki şu ilgili bölümlerini senin için çıkardım:',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (providerFailureNotice != null) ...<Widget>[
          Container(
            key: const Key('guidance_provider_failure_banner'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.colorScheme.error.withValues(alpha: 0.3),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.cloud_off_rounded,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        providerFailureNotice,
                        style: theme.textTheme.bodySmall?.copyWith(
                          height: 1.45,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                      if (widget.onOpenSettings != null) ...<Widget>[
                        const SizedBox(height: 4),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(0, 28),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: _openSettingsSafely,
                          child: const Text('Ayarları Aç'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (boundaryNotice != null) ...<Widget>[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: theme.colorScheme.secondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    boundaryNotice,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],

        // 1. Warm Human-Like Chat Bubble (Primary surface — NOT a search-engine dump)
        Builder(
          builder: (context) {
            final tts = widget.bubbleTtsController;
            final speakableText = paragraphs.join('\n\n').trim();
            final bubbleId =
                '${_activeSessionId ?? 'live'}_turn_${turnIndex}_${speakableText.hashCode}';
            final canSpeak = tts != null && speakableText.isNotEmpty;

            Widget buildBubbleCard(BubbleTtsPlaybackState? ttsState) {
              final isThisBubble =
                  ttsState != null && ttsState.activeBubbleId == bubbleId;
              final isLoadingThis =
                  isThisBubble && ttsState.phase == BubbleTtsPhase.loading;
              final isPlayingThis =
                  isThisBubble && ttsState.phase == BubbleTtsPhase.playing;
              final isPausedThis =
                  isThisBubble && ttsState.phase == BubbleTtsPhase.paused;
              final showPlayerBar = isPlayingThis || isPausedThis;
              final showErrorBar = ttsState != null &&
                  ttsState.phase == BubbleTtsPhase.error &&
                  ttsState.errorBubbleId == bubbleId &&
                  (ttsState.errorMessage?.isNotEmpty ?? false);

              final buttonIcon = isPlayingThis
                  ? Icons.pause_rounded
                  : (isPausedThis
                      ? Icons.play_arrow_rounded
                      : Icons.volume_up_rounded);
              final buttonLabel = isLoadingThis
                  ? 'Hazırlanıyor'
                  : (isPlayingThis
                      ? 'Duraklat'
                      : (isPausedThis ? 'Devam' : 'Dinle'));

              return Card(
                key: Key('companion_bubble_$turnIndex'),
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(4),
                    topRight: Radius.circular(18),
                    bottomLeft: Radius.circular(18),
                    bottomRight: Radius.circular(18),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Row(
                              children: <Widget>[
                                CircleAvatar(
                                  radius: 13,
                                  backgroundColor:
                                      theme.colorScheme.primaryContainer,
                                  child: Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 15,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'NurAI',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                if (modeTag != null) ...<Widget>[
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: theme
                                            .colorScheme.secondaryContainer
                                            .withValues(alpha: 0.5),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        modeTag,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                          color: theme.colorScheme.secondary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (canSpeak) ...<Widget>[
                            const SizedBox(width: 6),
                            Material(
                              color: isPlayingThis || isPausedThis
                                  ? theme.colorScheme.primaryContainer
                                  : theme.colorScheme.surfaceContainerHighest
                                      .withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(999),
                              child: InkWell(
                                key: Key('bubble_tts_button_$turnIndex'),
                                borderRadius: BorderRadius.circular(999),
                                onTap: () => unawaited(
                                  tts.toggleBubble(
                                    bubbleId: bubbleId,
                                    rawText: speakableText,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      if (isLoadingThis)
                                        SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: theme.colorScheme.primary,
                                          ),
                                        )
                                      else
                                        Icon(
                                          buttonIcon,
                                          size: 16,
                                          color: theme.colorScheme.primary,
                                        ),
                                      const SizedBox(width: 5),
                                      Text(
                                        buttonLabel,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                          color: theme.colorScheme.primary,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if (widget.vaultPort != null) ...<Widget>[
                            const SizedBox(width: 2),
                            BookmarkToggleButton(
                              key: Key('guidance_bookmark_turn_$turnIndex'),
                              isSaved: _savedChatTurnIds.contains(
                                _savedTurnIdFor(turnIndex, _turns[turnIndex]),
                              ),
                              iconSize: 19,
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              padding: EdgeInsets.zero,
                              unsavedTooltip: 'Yanıtı Kaydet',
                              savedTooltip: 'Yanıtı Kayıttan Kaldır',
                              onPressed: () => _toggleSaveTurn(
                                turnIndex,
                                _turns[turnIndex],
                                answer,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (showPlayerBar && tts != null) ...<Widget>[
                        const SizedBox(height: 10),
                        _buildBubbleTtsPlayerBar(
                          context: context,
                          theme: theme,
                          tts: tts,
                          state: ttsState,
                          turnIndex: turnIndex,
                        ),
                      ],
                      if (showErrorBar && tts != null) ...<Widget>[
                        const SizedBox(height: 10),
                        _buildBubbleTtsErrorBar(
                          theme: theme,
                          tts: tts,
                          state: ttsState,
                          turnIndex: turnIndex,
                        ),
                      ],
                      const SizedBox(height: 12),
                      for (var i = 0; i < paragraphs.length; i++) ...<Widget>[
                        Text(
                          paragraphs[i],
                          style:
                              theme.textTheme.bodyLarge?.copyWith(height: 1.66),
                        ),
                        if (i < paragraphs.length - 1)
                          const SizedBox(height: 10),
                      ],

                // Compact source pills + expandable Sources Drawer toggle right inside the bubble footer
                if (citations.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 14),
                  Divider(
                    height: 1,
                    color: theme.colorScheme.outlineVariant
                        .withValues(alpha: 0.55),
                  ),
                  const SizedBox(height: 10),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final chipMaxWidth =
                          (constraints.maxWidth - 44).clamp(120.0, 420.0);
                      return Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          ...citations
                              .take(
                                responseArchetype ==
                                        QueryResponseArchetype.curatedSelection
                                    ? citations.length
                                    : 2,
                              )
                              .map(
                                (cit) => ActionChip(
                                  visualDensity: VisualDensity.compact,
                                  avatar: Icon(
                                    Icons.menu_book_outlined,
                                    size: 14,
                                    color: theme.colorScheme.primary,
                                  ),
                                  label: ConstrainedBox(
                                    constraints:
                                        BoxConstraints(maxWidth: chipMaxWidth),
                                    child: Text(
                                      '${cit.passage.workTitle} · ${_shorten(cit.passage.chapterPath, 26)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall,
                                    ),
                                  ),
                                  onPressed: () => _openReaderSafely(
                                    workId: cit.passage.workId,
                                    initialPassageId: cit.passage.id,
                                    langCode:
                                        _inferLangCode(cit.passage.editionId),
                                  ),
                                ),
                              ),
                          TextButton.icon(
                            key: Key('toggle_sources_$turnIndex'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                            ),
                            onPressed: () =>
                                _toggleSourcesDrawer(turnIndex, answer),
                            icon: Icon(
                              isSourcesExpanded
                                  ? Icons.expand_less_rounded
                                  : Icons.library_books_outlined,
                              size: 16,
                            ),
                            label: Text(
                              isSourcesExpanded
                                  ? 'Kaynakları Gizle'
                                  : 'Dayanak Kaynakları Gör (${citations.length})',
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        );
            }

            if (!canSpeak) {
              return buildBubbleCard(null);
            }
            return ValueListenableBuilder<BubbleTtsPlaybackState>(
              valueListenable: tts,
              builder: (context, ttsState, _) => buildBubbleCard(ttsState),
            );
          },
        ),

        // 2. Collapsible Verified Risale-i Nur Source Cards + Plain Turkish Explanations
        if (citations.isNotEmpty && isSourcesExpanded) ...<Widget>[
          const SizedBox(height: 10),
          ...citations.map(
            (citation) => _buildCitationCard(context, theme, citation),
          ),
        ],

        // 3. One-tap conversational follow-up suggestions (hidden on pure greetings / no-citation turns)
        if (showQuickFollowUps &&
            citations.isNotEmpty &&
            responseArchetype != QueryResponseArchetype.socialGreeting) ...<Widget>[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              ActionChip(
                key: const Key('guidance_quick_elaborate'),
                avatar: Icon(
                  Icons.unfold_more_rounded,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                label: const Text('Daha detaylı açıkla'),
                onPressed: () => _submitMessage(
                  'Daha detaylı açıklar mısın?',
                  FollowUpIntent.elaborate,
                  true,
                ),
              ),
              ActionChip(
                key: const Key('guidance_quick_more_sources'),
                avatar: Icon(
                  Icons.library_books_outlined,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                label: const Text('Başka ne diyor?'),
                onPressed: () => _submitMessage(
                  'Başka pasajlarda ne diyor?',
                  FollowUpIntent.moreSources,
                  true,
                ),
              ),
              ActionChip(
                key: const Key('guidance_quick_simplify'),
                avatar: Icon(
                  Icons.translate_rounded,
                  size: 16,
                  color: theme.colorScheme.secondary,
                ),
                label: const Text('Daha sade anlat'),
                onPressed: () => _submitMessage(
                  'Bunu daha sade anlatır mısın?',
                  FollowUpIntent.simplify,
                  true,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  String _formatTtsDuration(Duration d) {
    final totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  String _formatTtsSpeed(double speed) {
    if ((speed - 0.85).abs() < 0.02) return '0.85x';
    if ((speed - 1.25).abs() < 0.02) return '1.25x';
    return '1.0x';
  }

  Widget _buildBubbleTtsPlayerBar({
    required BuildContext context,
    required ThemeData theme,
    required BubbleTtsController tts,
    required BubbleTtsPlaybackState state,
    required int turnIndex,
  }) {
    final isPlaying = state.phase == BubbleTtsPhase.playing;
    final durationMs = state.duration.inMilliseconds;
    final isLiveNoDuration = state.isStreamingLive && durationMs <= 0;
    final maxMs = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final posMs =
        state.position.inMilliseconds.clamp(0, maxMs.round()).toDouble();

    return Container(
      key: Key('bubble_tts_player_bar_$turnIndex'),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.2),
        ),
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            key: Key('bubble_tts_toggle_$turnIndex'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            tooltip: isPlaying ? 'Duraklat' : 'Devam et',
            onPressed: isPlaying
                ? () => unawaited(tts.pause())
                : () {
                    final activeId = state.activeBubbleId;
                    if (activeId != null) {
                      unawaited(
                        tts.toggleBubble(bubbleId: activeId, rawText: ''),
                      );
                    }
                  },
            icon: Icon(
              isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 19,
              color: theme.colorScheme.primary,
            ),
          ),
          Expanded(
            child: isLiveNoDuration
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        key: Key('bubble_tts_live_bar_$turnIndex'),
                        minHeight: 2.5,
                        backgroundColor:
                            theme.colorScheme.primary.withValues(alpha: 0.16),
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  )
                : SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 2.5,
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 5.5),
                      overlayShape:
                          const RoundSliderOverlayShape(overlayRadius: 9),
                    ),
                    child: Slider(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      value: posMs,
                      min: 0,
                      max: maxMs,
                      onChanged: durationMs > 0
                          ? (val) => unawaited(
                                tts.seek(Duration(milliseconds: val.round())),
                              )
                          : null,
                    ),
                  ),
          ),
          Text(
            isLiveNoDuration
                ? '${_formatTtsDuration(state.position)} · Canlı'
                : (durationMs > 0
                    ? '${_formatTtsDuration(state.position)}/${_formatTtsDuration(state.duration)}'
                    : _formatTtsDuration(state.position)),
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 10.5,
              color: theme.colorScheme.onSurfaceVariant,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 4),
          InkWell(
            key: Key('bubble_tts_speed_$turnIndex'),
            borderRadius: BorderRadius.circular(6),
            onTap: () => unawaited(tts.cycleSpeed()),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface.withValues(alpha: 0.75),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: theme.colorScheme.outlineVariant,
                ),
              ),
              child: Text(
                _formatTtsSpeed(state.speed),
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ),
          IconButton(
            key: Key('bubble_tts_stop_$turnIndex'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            tooltip: 'Durdur',
            onPressed: () => unawaited(tts.stop()),
            icon: Icon(
              Icons.stop_rounded,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBubbleTtsErrorBar({
    required ThemeData theme,
    required BubbleTtsController tts,
    required BubbleTtsPlaybackState state,
    required int turnIndex,
  }) {
    return Container(
      key: Key('bubble_tts_error_$turnIndex'),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: theme.colorScheme.error.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Icon(
            Icons.volume_off_rounded,
            size: 16,
            color: theme.colorScheme.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              state.errorMessage ?? 'Seslendirme başlatılamadı.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface,
                height: 1.35,
              ),
            ),
          ),
          if (state.suggestSettings && widget.onOpenSettings != null)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: () {
                tts.clearError();
                widget.onOpenSettings?.call();
              },
              child: const Text('Ayarlar'),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            tooltip: 'Kapat',
            onPressed: tts.clearError,
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCitationCard(
    BuildContext context,
    ThemeData theme,
    VerifiedCitation citation,
  ) {
    final passage = citation.passage;
    final idKey = passage.id.value;
    final explanation =
        _explanations[idKey] ?? widget.explainer?.peekCached(passage.id);
    final isLoadingExplanation = _loadingExplanations.contains(idKey);

    final fullText = passage.originalText;
    final isLong = fullText.length > 560;
    final isExpanded = _expandedFullPassages.contains(idKey);
    final displayedText = (isLong && !isExpanded)
        ? '${fullText.substring(0, 540).trimRight()}…'
        : fullText;

    final layout = AppResponsive.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: Padding(
          padding: EdgeInsets.all(layout.isExtraCompact ? 12 : 15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              LayoutBuilder(
                builder: (context, constraints) {
                  final titleBlock = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        passage.workTitle,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        passage.pageRef.isNotEmpty
                            ? '${passage.chapterPath} · ${passage.pageRef}'
                            : passage.chapterPath,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  );
                  final openBtn = TextButton.icon(
                    key: Key('open_in_book_$idKey'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => _openReaderSafely(
                      workId: passage.workId,
                      initialPassageId: passage.id,
                      langCode: _inferLangCode(passage.editionId),
                    ),
                    icon: const Icon(Icons.menu_book_outlined, size: 16),
                    label: const Text('Kitapta Aç'),
                  );

                  if (constraints.maxWidth < 320) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        titleBlock,
                        const SizedBox(height: 4),
                        openBtn,
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: titleBlock),
                      const SizedBox(width: 6),
                      openBtn,
                    ],
                  );
                },
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.32),
                  borderRadius: BorderRadius.circular(10),
                  border: Border(
                    left: BorderSide(
                      color: theme.colorScheme.primary.withValues(alpha: 0.55),
                      width: 3,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      displayedText,
                      style: theme.textTheme.bodyMedium?.copyWith(height: 1.62),
                    ),
                    if (isLong) ...<Widget>[
                      const SizedBox(height: 4),
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => setState(() {
                          if (isExpanded) {
                            _expandedFullPassages.remove(idKey);
                          } else {
                            _expandedFullPassages.add(idKey);
                          }
                        }),
                        child: Text(
                          isExpanded ? 'Daha az göster' : 'Metnin tamamını göster',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.explainer != null) ...<Widget>[
                const SizedBox(height: 10),
                if (isLoadingExplanation ||
                    (explanation != null && explanation.hasAnyContent))
                  PlainTurkishExplanationBox(
                    explanation: explanation,
                    loading: isLoadingExplanation,
                    onRefresh: _effectiveDeviceStatus.canRunLocalLlm
                        ? () => _loadExplanationForPassage(
                              passage,
                              forceRefresh: true,
                            )
                        : null,
                  )
                else if (explanation == null)
                  OutlinedButton.icon(
                    key: Key('guidance_explain_$idKey'),
                    onPressed: () => _loadExplanationForPassage(passage),
                    icon: const Icon(Icons.translate_rounded, size: 17),
                    label: const Text('Anlaşılır Türkçe Açıklamayı Göster'),
                  ),
              ],
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  if (widget.vaultPort != null)
                    BookmarkToggleButton(
                      key: Key('guidance_citation_bookmark_$idKey'),
                      isSaved: _bookmarkIdByPassageId.containsKey(idKey),
                      iconSize: 19,
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _toggleSaveCitedPassage(passage),
                    ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      foregroundColor: theme.colorScheme.outline,
                    ),
                    onPressed: () => showZeroPiiFeedbackDialog(
                      context: context,
                      passage: passage,
                      feedbackClient: widget.feedbackClient,
                    ),
                    icon: const Icon(Icons.flag_outlined, size: 15),
                    label: const Text('Hata Bildir'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _shorten(String text, int maxChars) {
    final clean = text.trim();
    if (clean.length <= maxChars) return clean;
    return '${clean.substring(0, maxChars - 1).trimRight()}…';
  }

  Widget _buildModelTierSelector(
    ThemeData theme, {
    required bool isProcessing,
  }) {
    final selected = _currentModelTier;
    final provider = widget.aiProviderController?.value;
    final freeHybridHigh = provider?.mode == AiProviderMode.chatGptOAuth &&
        provider?.isChatGptConnected == true &&
        provider?.chatGptPlanTier == ChatGptPlanCapability.freeBasic &&
        widget.isCloudProxyConfigured;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        key: const Key('chat_model_tier_selector'),
        children: <Widget>[
          for (final tier in ChatModelTier.values) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Tooltip(
                message: (tier == ChatModelTier.high && freeHybridHigh)
                    ? 'En derin ve kapsamlı yanıt (NurAI Bulut destekli)'
                    : AiProviderSettings.tierDescriptionTr(tier),
                child: ChoiceChip(
                  key: Key('chat_model_tier_${tier.name}'),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  showCheckmark: false,
                  avatar: Icon(
                    switch (tier) {
                      ChatModelTier.instant => Icons.bolt_rounded,
                      ChatModelTier.medium => Icons.balance_rounded,
                      ChatModelTier.high => Icons.auto_awesome_rounded,
                    },
                    size: 15,
                    color: selected == tier
                        ? theme.colorScheme.onPrimaryContainer
                        : theme.colorScheme.outline,
                  ),
                  label: Text(
                    AiProviderSettings.tierLabel(tier),
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight:
                          selected == tier ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                  selected: selected == tier,
                  onSelected:
                      isProcessing ? null : (_) => _selectModelTier(tier),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBottomComposer(
    BuildContext context,
    ThemeData theme, {
    required bool isProcessing,
  }) {
    final layout = AppResponsive.of(context);
    final compactComposer = layout.isShortViewport || layout.isExtraCompact;
    return Container(
      padding: EdgeInsets.fromLTRB(
        layout.isExtraCompact ? 8 : 12,
        compactComposer ? 6 : 8,
        layout.isExtraCompact ? 8 : 12,
        compactComposer ? 8 : 12,
      ),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildModelTierSelector(theme, isProcessing: isProcessing),
          SizedBox(height: compactComposer ? 6 : 8),
          if (_isListeningVoice || _voiceStatusMessage != null)
            _buildVoicePanel(
              theme,
              layout: layout,
              compactComposer: compactComposer,
              isProcessing: isProcessing,
            ),
          if (_queuedPrompts.isNotEmpty)
            _buildQueuedPromptBar(
              theme,
              layout: layout,
              compactComposer: compactComposer,
            ),
          TapRegion(
            groupId: _composerTapRegionGroupId,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                if (widget.speechInputPort != null)
                  Padding(
                    padding: EdgeInsets.only(
                      right: layout.isExtraCompact ? 2 : 6,
                      bottom: 2,
                    ),
                    child: IconButton(
                      key: const Key('guidance_voice_input_button'),
                      visualDensity: layout.isExtraCompact
                          ? VisualDensity.compact
                          : VisualDensity.standard,
                      tooltip: _isListeningVoice
                          ? 'Dinlemeyi Durdur'
                          : 'Sesle Anlat (Yerel)',
                      onPressed: (isProcessing && !_isListeningVoice)
                          ? null
                          : _toggleVoiceInput,
                      icon: Icon(
                        _isListeningVoice
                            ? Icons.stop_circle_rounded
                            : Icons.mic_none_rounded,
                        color: (isProcessing && !_isListeningVoice)
                            ? theme.disabledColor
                            : _isListeningVoice
                                ? theme.colorScheme.error
                                : theme.colorScheme.primary,
                      ),
                    ),
                  ),
                Expanded(
                  child: TextField(
                    key: const Key('guidance_narrative_input'),
                    controller: _inputController,
                    focusNode: _inputFocusNode,
                    groupId: _composerTapRegionGroupId,
                    autofocus: false,
                    keyboardType: TextInputType.text,
                    textCapitalization: TextCapitalization.sentences,
                    minLines: 1,
                    maxLines: layout.isShortViewport ? 2 : 4,
                    textInputAction: TextInputAction.send,
                    onTapOutside: (_) => _dismissKeyboard(),
                    onChanged: (_) {
                      if (!_isListeningVoice && _voiceStatusMessage != null) {
                        _voiceAutoDismissTimer?.cancel();
                        setState(() {
                          _voicePhase = VoiceInputPhase.idle;
                          _voiceStatusMessage = null;
                        });
                      }
                    },
                    onSubmitted: (_) => _submitMessage(),
                    decoration: InputDecoration(
                      hintText: _isListeningVoice
                          ? 'Konuşabilirsin, sözlerin burada belirecek...'
                          : _turns.isEmpty
                              ? 'İçini dök veya bir şey sor...'
                              : 'Sohbete devam et...',
                      enabledBorder: _isListeningVoice
                          ? OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                color: theme.colorScheme.error
                                    .withValues(alpha: 0.55),
                                width: 1.4,
                              ),
                            )
                          : null,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: layout.isExtraCompact ? 12 : 14,
                        vertical: compactComposer ? 10 : 12,
                      ),
                    ),
                  ),
                ),
                SizedBox(width: layout.isExtraCompact ? 6 : 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: IconButton.filled(
                    key: const Key('guidance_submit_button'),
                    tooltip: isProcessing ? 'Sıraya Ekle' : 'Gönder',
                    onPressed: () => _submitMessage(),
                    icon: Icon(
                      isProcessing
                          ? Icons.schedule_send_rounded
                          : Icons.arrow_upward_rounded,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQueuedPromptBar(
    ThemeData theme, {
    required AppResponsive layout,
    required bool compactComposer,
  }) {
    final next = _queuedPrompts.first;
    final count = _queuedPrompts.length;
    return Container(
      key: const Key('guidance_queued_prompt_bar'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: EdgeInsets.fromLTRB(
        layout.isExtraCompact ? 10 : 12,
        compactComposer ? 6 : 8,
        6,
        compactComposer ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.48),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.colorScheme.secondary.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.schedule_send_rounded,
                  size: 15,
                  color: theme.colorScheme.secondary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      count > 1 ? 'Sıradaki soru ($count)' : 'Sıradaki soru',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.secondary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      next.text,
                      key: const Key('guidance_queued_prompt_text'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('guidance_queue_cancel_button'),
                tooltip: 'Sıradan Kaldır',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                padding: EdgeInsets.zero,
                onPressed: _cancelQueuedPrompt,
                icon: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              TextButton.icon(
                key: const Key('guidance_queue_edit_button'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                ),
                onPressed: _editQueuedPrompt,
                icon: const Icon(Icons.edit_outlined, size: 15),
                label: const Text(
                  'Düzenle',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: FilledButton.tonalIcon(
                  key: const Key('guidance_queue_send_now_button'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 30),
                  ),
                  onPressed: _sendQueuedPromptImmediately,
                  icon: const Icon(Icons.send_rounded, size: 14),
                  label: Text(
                    layout.isExtraCompact ? 'Şimdi Gönder' : 'Beklemeden Gönder',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVoicePanel(
    ThemeData theme, {
    required AppResponsive layout,
    required bool compactComposer,
    required bool isProcessing,
  }) {
    if (_isListeningVoice) {
      final isStarting = _voicePhase == VoiceInputPhase.starting;
      final headline = isStarting
          ? (_voiceStatusMessage ?? 'Cihaz içi mikrofon başlatılıyor...')
          : 'Dinleniyor · ${_formatVoiceElapsed(_voiceElapsedSeconds)}';
      final showSubline = !isStarting &&
          !(layout.isExtraCompact && layout.isShortViewport);

      return Container(
        key: const Key('guidance_voice_active_panel'),
        margin: const EdgeInsets.only(bottom: 8),
        padding: EdgeInsets.fromLTRB(
          layout.isExtraCompact ? 10 : 12,
          compactComposer ? 6 : 8,
          6,
          compactComposer ? 6 : 8,
        ),
        decoration: BoxDecoration(
          color: theme.colorScheme.errorContainer.withValues(alpha: 0.42),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: theme.colorScheme.error.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          children: <Widget>[
            _VoiceLevelBars(
              key: const Key('guidance_voice_level_bars'),
              level: _voiceSoundLevel,
              color: theme.colorScheme.error,
              isStarting: isStarting,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    headline,
                    key: (isStarting || !showSubline)
                        ? const Key('guidance_voice_status_text')
                        : null,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (showSubline)
                    Text(
                      _voiceStatusMessage ??
                          'Yalnızca cihaz içi · buluta ses gitmez',
                      key: const Key('guidance_voice_status_text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onErrorContainer
                            .withValues(alpha: 0.8),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              key: const Key('guidance_voice_close_button'),
              tooltip: 'İptal Et',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(
                minWidth: 32,
                minHeight: 32,
              ),
              padding: EdgeInsets.zero,
              onPressed: () =>
                  _stopVoiceInput(clearStatus: true, revertText: true),
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
            const SizedBox(width: 2),
            TextButton(
              key: const Key('guidance_voice_done_button'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: theme.colorScheme.error,
                backgroundColor:
                    theme.colorScheme.surface.withValues(alpha: 0.78),
                padding: EdgeInsets.symmetric(
                  horizontal: layout.isExtraCompact ? 8 : 10,
                  vertical: 4,
                ),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () =>
                  _stopVoiceInput(clearStatus: true, revertText: false),
              child: const Text(
                'Bitir',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      );
    }

    final isError = _voicePhase == VoiceInputPhase.error;
    final isCompleted = _voicePhase == VoiceInputPhase.completed;
    final bgColor = isError
        ? theme.colorScheme.errorContainer.withValues(alpha: 0.36)
        : isCompleted
            ? theme.colorScheme.primaryContainer.withValues(alpha: 0.42)
            : theme.colorScheme.secondaryContainer.withValues(alpha: 0.45);
    final accentColor = isError
        ? theme.colorScheme.error
        : isCompleted
            ? theme.colorScheme.primary
            : theme.colorScheme.secondary;
    final iconData = isError
        ? Icons.mic_off_rounded
        : isCompleted
            ? Icons.check_circle_outline_rounded
            : Icons.mic_none_rounded;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: accentColor.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(iconData, size: 17, color: accentColor),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                _voiceStatusMessage ?? '',
                key: const Key('guidance_voice_status_text'),
                softWrap: true,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: accentColor,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ),
          ),
          if (isError && !isProcessing && !layout.isExtraCompact)
            TextButton(
              key: const Key('guidance_voice_retry_button'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: accentColor,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: _toggleVoiceInput,
              child: const Text('Tekrar'),
            ),
          IconButton(
            key: const Key('guidance_voice_close_button'),
            tooltip: 'Kapat',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(
              minWidth: 32,
              minHeight: 32,
            ),
            padding: EdgeInsets.zero,
            onPressed: () =>
                _stopVoiceInput(clearStatus: true, revertText: false),
            icon: Icon(Icons.close_rounded, size: 18, color: accentColor),
          ),
        ],
      ),
    );
  }
}

class _VoiceLevelBars extends StatelessWidget {
  const _VoiceLevelBars({
    super.key,
    required this.level,
    required this.color,
    required this.isStarting,
  });

  final double level;
  final Color color;
  final bool isStarting;

  static const List<double> _barWeights = <double>[0.45, 0.8, 1.0, 0.72, 0.4];

  @override
  Widget build(BuildContext context) {
    final activeLevel = isStarting ? 0.18 : (0.18 + level * 0.82);
    return SizedBox(
      width: 24,
      height: 18,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          for (final w in _barWeights)
            AnimatedContainer(
              duration: const Duration(milliseconds: 110),
              curve: Curves.easeOut,
              width: 3,
              height: (4.0 + 14.0 * activeLevel * w).clamp(4.0, 18.0),
              decoration: BoxDecoration(
                color: color.withValues(alpha: isStarting ? 0.55 : 0.9),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
        ],
      ),
    );
  }
}

class _SmoothStreamingReplyView extends StatefulWidget {
  const _SmoothStreamingReplyView({
    required this.targetText,
    required this.bodyStyle,
  });

  final String targetText;
  final TextStyle? bodyStyle;

  @override
  State<_SmoothStreamingReplyView> createState() =>
      _SmoothStreamingReplyViewState();
}

class _SmoothStreamingReplyViewState extends State<_SmoothStreamingReplyView> {
  Timer? _paceTimer;
  int _visibleLength = 0;

  @override
  void initState() {
    super.initState();
    _syncTarget();
  }

  @override
  void didUpdateWidget(covariant _SmoothStreamingReplyView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.targetText != oldWidget.targetText) {
      _syncTarget();
    }
  }

  @override
  void dispose() {
    _paceTimer?.cancel();
    super.dispose();
  }

  void _syncTarget() {
    final targetLen = widget.targetText.length;
    if (targetLen < _visibleLength) {
      _visibleLength = targetLen;
    }
    if (targetLen <= _visibleLength) {
      _paceTimer?.cancel();
      _paceTimer = null;
      return;
    }
    // Never fall too far behind if huge bursts arrive.
    if (targetLen - _visibleLength > 240) {
      _visibleLength = targetLen - 120;
    }
    _paceTimer ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!mounted) {
        _paceTimer?.cancel();
        _paceTimer = null;
        return;
      }
      final len = widget.targetText.length;
      final remaining = len - _visibleLength;
      if (remaining <= 0) {
        _paceTimer?.cancel();
        _paceTimer = null;
        return;
      }
      final step = remaining > 60
          ? 12
          : remaining > 24
              ? 6
              : 3;
      setState(() {
        _visibleLength =
            (_visibleLength + step) > len ? len : (_visibleLength + step);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final safeLen = _visibleLength.clamp(0, widget.targetText.length);
    final display = safeLen == 0
        ? widget.targetText
        : widget.targetText.substring(0, safeLen);
    final paragraphs = display
        .split(RegExp(r'\n\s*\n'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    if (paragraphs.isEmpty) return const _StreamingCursor();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (var i = 0; i < paragraphs.length; i++) ...<Widget>[
          if (i == paragraphs.length - 1)
            Text.rich(
              TextSpan(
                style: widget.bodyStyle,
                children: <InlineSpan>[
                  TextSpan(text: paragraphs[i]),
                  const WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(
                      padding: EdgeInsets.only(left: 3),
                      child: _StreamingCursor(),
                    ),
                  ),
                ],
              ),
            )
          else
            Text(paragraphs[i], style: widget.bodyStyle),
          if (i < paragraphs.length - 1) const SizedBox(height: 10),
        ],
      ],
    );
  }
}

class _StreamingCursor extends StatefulWidget {
  const _StreamingCursor();

  @override
  State<_StreamingCursor> createState() => _StreamingCursorState();
}

class _StreamingCursorState extends State<_StreamingCursor>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return FadeTransition(
      opacity: Tween<double>(begin: 0.2, end: 1.0).animate(_controller),
      child: Container(
        key: const Key('streaming_cursor'),
        width: 7,
        height: 16,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}
