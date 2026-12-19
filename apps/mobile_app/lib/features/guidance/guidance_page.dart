import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:guidance_domain/guidance_domain.dart';

import '../../services/ai_provider_config.dart';
import '../../services/edge_worker_http_clients.dart';
import '../../services/native_device_runtime_bridge.dart';
import '../../services/on_device_speech_service.dart';
import '../../services/passage_plain_turkish_explainer.dart';
import '../../theme/app_theme.dart';
import '../common/plain_turkish_explanation_box.dart';
import '../feedback/zero_pii_feedback_dialog.dart';
import 'companion_thinking_bubble.dart';

final class _GuidanceTurn {
  const _GuidanceTurn({
    required this.question,
    this.answer,
    this.error,
    this.isPending = false,
  });

  final String question;
  final GroundedAnswer? answer;
  final String? error;
  final bool isPending;

  _GuidanceTurn copyWith({
    GroundedAnswer? answer,
    String? error,
    bool? isPending,
  }) {
    return _GuidanceTurn(
      question: question,
      answer: answer ?? this.answer,
      error: error ?? this.error,
      isPending: isPending ?? this.isPending,
    );
  }
}

class GuidancePage extends StatefulWidget {
  const GuidancePage({
    super.key,
    required this.onOpenReader,
    this.speechInputPort,
    this.telemetryPort,
    this.feedbackClient,
    this.explainer,
    this.lexiconPort,
    this.aiProviderController,
    this.onOpenSettings,
    this.onOpenPackManager,
    this.initialLocalModelInstalled = false,
    this.pendingPromptListenable,
  });

  final void Function({
    required String workId,
    PassageId? initialPassageId,
    String? langCode,
  }) onOpenReader;
  final OnDeviceSpeechInputPort? speechInputPort;
  final DeviceTelemetryPort? telemetryPort;
  final ZeroPiiFeedbackClientPort? feedbackClient;
  final PassagePlainTurkishExplainer? explainer;
  final LexiconLookupPort? lexiconPort;
  final AiProviderController? aiProviderController;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenPackManager;
  final bool initialLocalModelInstalled;
  final ValueListenable<String?>? pendingPromptListenable;

  @override
  State<GuidancePage> createState() => _GuidancePageState();
}

class _GuidancePageState extends State<GuidancePage> {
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
  final ScrollController _scrollController = ScrollController();

  final List<_GuidanceTurn> _turns = <_GuidanceTurn>[];
  final Set<int> _expandedSourceTurns = <int>{};
  final Map<String, PlainTurkishExplanation> _explanations =
      <String, PlainTurkishExplanation>{};
  final Set<String> _loadingExplanations = <String>{};
  final Set<String> _expandedFullPassages = <String>{};

  late DeviceRuntimeStatus _deviceStatus;
  bool _isListeningVoice = false;
  String? _voiceStatusMessage;
  final Stopwatch _turnStopwatch = Stopwatch();
  ReasoningEffort _localEffortFallback = ReasoningEffort.medium;
  ReasoningEffort _activeTurnEffort = ReasoningEffort.medium;
  final Map<ReasoningEffort, int> _estimatedLocalSecondsByEffort =
      <ReasoningEffort, int>{
    ReasoningEffort.instant: 20,
    ReasoningEffort.medium: 35,
    ReasoningEffort.high: 50,
    ReasoningEffort.extraHigh: 65,
  };
  final Map<ReasoningEffort, int> _estimatedCloudSecondsByEffort =
      <ReasoningEffort, int>{
    ReasoningEffort.instant: 3,
    ReasoningEffort.medium: 7,
    ReasoningEffort.high: 14,
    ReasoningEffort.extraHigh: 22,
  };

  ReasoningEffort get _currentEffort =>
      widget.aiProviderController?.value.reasoningEffort ??
      _localEffortFallback;

  void _selectEffort(ReasoningEffort effort) {
    final controller = widget.aiProviderController;
    if (controller != null) {
      controller.setReasoningEffort(effort);
    }
    setState(() => _localEffortFallback = effort);
  }

  @override
  void initState() {
    super.initState();
    _deviceStatus = DeviceRuntimeStatus(
      tier: widget.initialLocalModelInstalled
          ? DeviceCapabilityTier.tier8GbStandardLlm
          : DeviceCapabilityTier.tier3GbLibraryOnly,
      isLocalModelInstalled: widget.initialLocalModelInstalled,
    );
    _loadHardwareTelemetry();
    widget.aiProviderController?.addListener(_onProviderChanged);
    widget.pendingPromptListenable?.addListener(_onPendingPromptChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _consumePendingPrompt();
    });
  }

  @override
  void didUpdateWidget(covariant GuidancePage oldWidget) {
    super.didUpdateWidget(oldWidget);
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
  void dispose() {
    widget.aiProviderController?.removeListener(_onProviderChanged);
    widget.pendingPromptListenable?.removeListener(_onPendingPromptChanged);
    widget.speechInputPort?.stopListening();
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
        widget.aiProviderController?.value.isCloudActiveAndReady == true;
    if (cloudReady) {
      return const DeviceRuntimeStatus(
        tier: DeviceCapabilityTier.tier12GbExtendedLlm,
        isLocalModelInstalled: true,
      );
    }
    return _deviceStatus;
  }

  Future<void> _toggleVoiceInput() async {
    final speech = widget.speechInputPort;
    if (speech == null) return;

    if (_isListeningVoice || speech.isListening) {
      await speech.stopListening();
      if (!mounted) return;
      setState(() {
        _isListeningVoice = false;
        _voiceStatusMessage = 'Sesli dinleme durduruldu.';
      });
      return;
    }

    setState(() {
      _isListeningVoice = true;
      _voiceStatusMessage = 'Cihaz içi mikrofon başlatılıyor...';
    });

    final err = await speech.startTurkishOnDeviceListening(
      onTranscript: (text) {
        if (!mounted) return;
        setState(() {
          _inputController.text = text;
          _inputController.selection = TextSelection.fromPosition(
            TextPosition(offset: _inputController.text.length),
          );
        });
      },
      onStatus: (status) {
        if (!mounted) return;
        setState(() {
          _voiceStatusMessage = status;
          if (!speech.isListening) {
            _isListeningVoice = false;
          }
        });
      },
    );

    if (!mounted) return;
    if (err != null) {
      setState(() {
        _isListeningVoice = false;
        _voiceStatusMessage = err;
      });
    }
  }

  bool get _hasGroundedHistory => _turns.any(
        (t) =>
            t.answer is VerifiedBridgeAnswer ||
            t.answer is EditorCardOnlyAnswer,
      );

  void _startFreshAndSubmit(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final selectedEffort = _currentEffort;
    _activeTurnEffort = selectedEffort;
    setState(() {
      _turns
        ..clear()
        ..add(_GuidanceTurn(question: trimmed, isPending: true));
      _expandedSourceTurns.clear();
      _inputController.clear();
    });
    _turnStopwatch
      ..reset()
      ..start();

    context.read<GuidanceBloc>().add(
          NarrativeSubmitted(
            userText: trimmed,
            deviceStatus: _effectiveDeviceStatus,
            reasoningEffort: selectedEffort,
          ),
        );
    _scrollToBottom();
  }

  void _submitMessage([String? overrideText, FollowUpIntent? explicitIntent]) {
    final text = (overrideText ?? _inputController.text).trim();
    if (text.isEmpty) return;

    final selectedEffort = _currentEffort;
    _activeTurnEffort = selectedEffort;
    final useFollowUp = explicitIntent != null || _hasGroundedHistory;
    setState(() {
      _turns.add(_GuidanceTurn(question: text, isPending: true));
      _inputController.clear();
    });
    _turnStopwatch
      ..reset()
      ..start();

    final bloc = context.read<GuidanceBloc>();
    if (useFollowUp) {
      bloc.add(
        FollowUpSubmitted(
          followUpText: text,
          deviceStatus: _effectiveDeviceStatus,
          explicitIntent: explicitIntent,
          reasoningEffort: selectedEffort,
        ),
      );
    } else {
      bloc.add(
        NarrativeSubmitted(
          userText: text,
          deviceStatus: _effectiveDeviceStatus,
          reasoningEffort: selectedEffort,
        ),
      );
    }
    _scrollToBottom();
  }

  void _resetChat() {
    setState(() {
      _turns.clear();
      _expandedSourceTurns.clear();
      _inputController.clear();
      _voiceStatusMessage = null;
    });
    context.read<GuidanceBloc>().add(const GuidanceSessionCleared());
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

  void _handleBlocState(BuildContext context, GuidanceState state) {
    switch (state) {
      case GuidanceIdle():
        _turnStopwatch.stop();
        if (_turns.isNotEmpty) {
          setState(() {
            _turns.clear();
            _expandedSourceTurns.clear();
          });
        }
      case GuidanceProcessing():
        break;
      case GuidanceAnswered(:final answer):
        if (_turnStopwatch.isRunning) {
          _turnStopwatch.stop();
          final elapsedSec = (_turnStopwatch.elapsedMilliseconds / 1000).round();
          if (answer is VerifiedBridgeAnswer && elapsedSec >= 2) {
            final isCloud =
                widget.aiProviderController?.value.isCloudActiveAndReady == true;
            final effort = _activeTurnEffort;
            if (isCloud) {
              final prev = _estimatedCloudSecondsByEffort[effort] ?? 8;
              _estimatedCloudSecondsByEffort[effort] =
                  ((prev * 0.55) + (elapsedSec * 0.45)).round().clamp(3, 60);
            } else {
              final prev = _estimatedLocalSecondsByEffort[effort] ?? 28;
              _estimatedLocalSecondsByEffort[effort] =
                  ((prev * 0.55) + (elapsedSec * 0.45)).round().clamp(6, 120);
            }
          }
        }
        late int resolvedTurnIndex;
        setState(() {
          if (_turns.isNotEmpty && _turns.last.isPending) {
            resolvedTurnIndex = _turns.length - 1;
            _turns[resolvedTurnIndex] = _turns.last.copyWith(
              answer: answer,
              isPending: false,
            );
          } else {
            resolvedTurnIndex = _turns.length;
            _turns.add(_GuidanceTurn(question: '', answer: answer));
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
          if (!hasBubbleProse) {
            _expandedSourceTurns.add(resolvedTurnIndex);
          }
        });
        _scrollToBottom();
        if (_expandedSourceTurns.contains(resolvedTurnIndex)) {
          final citations = _extractCitations(answer);
          if (citations.isNotEmpty) {
            _explainExpandedCitations(citations, answer: answer);
          }
        }
      case GuidanceError(:final message):
        _turnStopwatch.stop();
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
    }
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

  Future<void> _loadExplanationForPassage(Passage passage) async {
    final explainer = widget.explainer;
    if (explainer == null) return;

    final idKey = passage.id.value;
    final useAi = _effectiveDeviceStatus.canRunLocalLlm;
    final cached = _explanations[idKey] ?? explainer.peekCached(passage.id);
    if (cached != null && (cached.isFromLocalAi || !useAi)) {
      if (_explanations[idKey] == null && mounted) {
        setState(() => _explanations[idKey] = cached);
      }
      return;
    }

    if (_loadingExplanations.contains(idKey)) return;

    if (mounted) {
      setState(() => _loadingExplanations.add(idKey));
    }

    final result = await explainer.explainPassage(
      passage,
      useLocalAi: useAi,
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
        return CalmContentFrame(
          child: Column(
            children: <Widget>[
              _buildHeader(context, theme),
              Expanded(
                child: _turns.isEmpty && !isProcessing
                    ? _buildEmptyState(context, theme)
                    : _buildConversationList(
                        context,
                        theme,
                        processingState:
                            state is GuidanceProcessing ? state : null,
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
    final subtitle = widget.aiProviderController?.value.statusSubtitleTr ??
        '%100 cihaz içi · Yalnızca doğrulanmış Risale-i Nur kaynakları';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Risale-i Nur Sohbeti',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  key: const Key('guidance_provider_status_subtitle'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ],
            ),
          ),
          if (_turns.isNotEmpty)
            TextButton.icon(
              key: const Key('guidance_new_chat_button'),
              onPressed: _resetChat,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Yeni Sohbet'),
            ),
          if (widget.onOpenSettings != null)
            IconButton(
              tooltip: 'Sohbet Motoru ve Ayarlar',
              onPressed: widget.onOpenSettings,
              icon: const Icon(Icons.tune_rounded),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      children: <Widget>[
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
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
                    Text(
                      'Hoş geldin, içini dökebilirsin',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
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
        const SizedBox(height: 16),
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
                onTap: () => _submitMessage(example.prompt),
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
    );
  }

  Widget _buildConversationList(
    BuildContext context,
    ThemeData theme, {
    required GuidanceProcessing? processingState,
  }) {
    final isProcessing = processingState != null;
    final isCloudProvider =
        widget.aiProviderController?.value.isCloudActiveAndReady == true;
    final pendingEffort =
        processingState?.reasoningEffort ?? _activeTurnEffort;
    final estimatedSeconds = isCloudProvider
        ? (_estimatedCloudSecondsByEffort[pendingEffort] ?? 8)
        : (_estimatedLocalSecondsByEffort[pendingEffort] ?? 28);
    return ListView.separated(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      itemCount: _turns.length,
      separatorBuilder: (_, __) => const SizedBox(height: 20),
      itemBuilder: (context, index) {
        final turn = _turns[index];
        final isLatestTurn = index == _turns.length - 1;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (turn.question.isNotEmpty) ...<Widget>[
              Align(
                alignment: Alignment.centerRight,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 12,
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
              ),
              const SizedBox(height: 12),
            ],
            if (turn.isPending)
              CompanionThinkingBubble(
                stage: processingState?.stage ?? GuidanceProgressStage.searching,
                matchedWorkTitles:
                    processingState?.matchedWorkTitles ?? const <String>[],
                matchedPassageCount: processingState?.matchedPassageCount ?? 0,
                isCloudProvider: isCloudProvider,
                estimatedSeconds: estimatedSeconds,
                isFollowUp: index > 0,
                reasoningEffort: pendingEffort,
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
                showQuickFollowUps: isLatestTurn && !isProcessing,
              ),
          ],
        );
      },
    );
  }

  Widget _buildAnswerView(
    BuildContext context,
    ThemeData theme,
    GroundedAnswer answer, {
    required int turnIndex,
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
                    Text(
                      'Acil Destek',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.error,
                        fontWeight: FontWeight.w700,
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
                    Text(
                      'Sağlık Uyarısı',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.error,
                        fontWeight: FontWeight.w700,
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
                    Text(
                      'Kapsam Sınırı',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.secondary,
                        fontWeight: FontWeight.w700,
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
                    Text(
                      'Doğrudan Kaynak Bulunamadı',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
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
        :final reasoningEffort,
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
          reasoningEffort: reasoningEffort,
          showQuickFollowUps: showQuickFollowUps,
        ),
      EditorCardOnlyAnswer(
        :final verifiedCitations,
        :final editorCards,
        :final boundaryNotice,
        :final responseIntent,
      ) =>
        _buildCompanionChatTurn(
          context: context,
          theme: theme,
          answer: answer,
          turnIndex: turnIndex,
          boundaryNotice: boundaryNotice,
          companionReply: null,
          claims: const <VerifiedClaim>[],
          editorCards: editorCards,
          citations: verifiedCitations,
          responseIntent: responseIntent,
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
    required String? companionReply,
    required List<VerifiedClaim> claims,
    required List<VerifiedBridgeCard> editorCards,
    required List<VerifiedCitation> citations,
    required FollowUpIntent responseIntent,
    ReasoningEffort? reasoningEffort,
    required bool showQuickFollowUps,
  }) {
    final isSourcesExpanded = _expandedSourceTurns.contains(turnIndex);
    final modeTag = switch (responseIntent) {
      FollowUpIntent.elaborate => 'Devam · Derinleştirme',
      FollowUpIntent.moreSources => 'Farklı Kaynaklar',
      FollowUpIntent.simplify => 'Sade Anlatım',
      FollowUpIntent.standard => null,
    };
    final effortBadge = switch (reasoningEffort) {
      ReasoningEffort.instant => 'Instant',
      ReasoningEffort.high => 'High · Derin',
      ReasoningEffort.extraHigh => 'Extra High · Çok Derin',
      _ => null,
    };

    // Prepare warm readable paragraphs for the chat bubble, replacing/stripping any raw internal ID tags.
    final paragraphs = <String>[];
    if (companionReply != null && companionReply.trim().isNotEmpty) {
      final cleaned = sanitizeCompanionProse(companionReply);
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
        Card(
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
                    if (effortBadge != null) ...<Widget>[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer
                              .withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          effortBadge,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    if (modeTag != null) ...<Widget>[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.secondaryContainer
                              .withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          modeTag,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.secondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                for (var i = 0; i < paragraphs.length; i++) ...<Widget>[
                  Text(
                    paragraphs[i],
                    style: theme.textTheme.bodyLarge?.copyWith(height: 1.66),
                  ),
                  if (i < paragraphs.length - 1) const SizedBox(height: 10),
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
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      ...citations.take(2).map(
                            (cit) => ActionChip(
                              visualDensity: VisualDensity.compact,
                              avatar: Icon(
                                Icons.menu_book_outlined,
                                size: 14,
                                color: theme.colorScheme.primary,
                              ),
                              label: Text(
                                '${cit.passage.workTitle} · ${_shorten(cit.passage.chapterPath, 26)}',
                                style: theme.textTheme.labelSmall,
                              ),
                              onPressed: () => widget.onOpenReader(
                                workId: cit.passage.workId,
                                initialPassageId: cit.passage.id,
                                langCode: _inferLangCode(cit.passage.editionId),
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
                        onPressed: () => _toggleSourcesDrawer(turnIndex, answer),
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
                  ),
                ],
              ],
            ),
          ),
        ),

        // 2. Collapsible Verified Risale-i Nur Source Cards + Plain Turkish Explanations
        if (citations.isNotEmpty && isSourcesExpanded) ...<Widget>[
          const SizedBox(height: 10),
          ...citations.map(
            (citation) => _buildCitationCard(context, theme, citation),
          ),
        ],

        // 3. One-tap conversational follow-up suggestions
        if (showQuickFollowUps) ...<Widget>[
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
                ),
              ),
            ],
          ),
        ],
      ],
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

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Column(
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
                    ),
                  ),
                  TextButton.icon(
                    key: Key('open_in_book_$idKey'),
                    onPressed: () => widget.onOpenReader(
                      workId: passage.workId,
                      initialPassageId: passage.id,
                      langCode: _inferLangCode(passage.editionId),
                    ),
                    icon: const Icon(Icons.menu_book_outlined, size: 16),
                    label: const Text('Kitapta Aç'),
                  ),
                ],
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
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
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

  Widget _buildEffortSelectorRow(
    ThemeData theme, {
    required bool isProcessing,
  }) {
    final selected = _currentEffort;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        key: const Key('reasoning_effort_selector_row'),
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 8, left: 2),
            child: Text(
              'Derinlik:',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.outline,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final effort in ReasoningEffort.values) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Tooltip(
                message: AiProviderSettings.reasoningEffortDescriptionTr(effort),
                child: ChoiceChip(
                  key: Key('effort_chip_${effort.name}'),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  showCheckmark: false,
                  avatar: Icon(
                    switch (effort) {
                      ReasoningEffort.instant => Icons.bolt_rounded,
                      ReasoningEffort.medium => Icons.balance_rounded,
                      ReasoningEffort.high => Icons.auto_awesome_rounded,
                      ReasoningEffort.extraHigh => Icons.psychology_rounded,
                    },
                    size: 15,
                    color: selected == effort
                        ? theme.colorScheme.onPrimaryContainer
                        : theme.colorScheme.outline,
                  ),
                  label: Text(
                    AiProviderSettings.reasoningEffortLabel(effort),
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: selected == effort
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                  ),
                  selected: selected == effort,
                  onSelected: isProcessing ? null : (_) => _selectEffort(effort),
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
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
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
          _buildEffortSelectorRow(theme, isProcessing: isProcessing),
          const SizedBox(height: 8),
          if (_voiceStatusMessage != null) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 6),
              child: Text(
                _voiceStatusMessage!,
                key: const Key('guidance_voice_status_text'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.secondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              if (widget.speechInputPort != null)
                Padding(
                  padding: const EdgeInsets.only(right: 6, bottom: 2),
                  child: IconButton(
                    key: const Key('guidance_voice_input_button'),
                    tooltip: _isListeningVoice
                        ? 'Dinlemeyi Durdur'
                        : 'Sesle Anlat (Yerel)',
                    onPressed: _toggleVoiceInput,
                    icon: Icon(
                      _isListeningVoice
                          ? Icons.stop_circle_rounded
                          : Icons.mic_none_rounded,
                      color: _isListeningVoice
                          ? theme.colorScheme.error
                          : theme.colorScheme.primary,
                    ),
                  ),
                ),
              Expanded(
                child: TextField(
                  key: const Key('guidance_narrative_input'),
                  controller: _inputController,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: isProcessing ? null : (_) => _submitMessage(),
                  decoration: InputDecoration(
                    hintText: _turns.isEmpty
                        ? 'İçini dök veya bir şey sor...'
                        : 'Sohbete devam et...',
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: IconButton.filled(
                  key: const Key('guidance_submit_button'),
                  tooltip: 'Gönder',
                  onPressed: isProcessing ? null : () => _submitMessage(),
                  icon: const Icon(Icons.arrow_upward_rounded),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Cleans any raw internal passage IDs (e.g. `[TR-SOZLER-00001]` or inflected
/// `[TR-HASTALAR-RISALESI-00009]’da`) out of conversational prose without leaving
/// dangling apostrophes or empty parentheses.
String sanitizeCompanionProse(String raw) {
  var text = raw.replaceAll(
    RegExp(r'\s*\(\s*\[?(?:TR|AR|EN|SYN)-[A-Z0-9-]+\]?\s*\)'),
    '',
  );

  text = text.replaceAllMapped(
    RegExp(
      r'(^|[.!?]\s+|\n\s*)\[(?:TR|AR|EN|SYN)-[A-Z0-9-]+\][’\x27]([a-zA-ZçğıöşüÇĞİÖŞÜ]+)',
    ),
    (m) => '${m.group(1)}${_turkishSectionPhrase(m.group(2)!, capitalize: true)}',
  );

  text = text.replaceAllMapped(
    RegExp(r'\[(?:TR|AR|EN|SYN)-[A-Z0-9-]+\][’\x27]([a-zA-ZçğıöşüÇĞİÖŞÜ]+)'),
    (m) => _turkishSectionPhrase(m.group(1)!, capitalize: false),
  );

  return text
      .replaceAll(RegExp(r'\s*\[(?:TR|AR|EN|SYN)-[A-Z0-9-]+\]'), '')
      .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
      .trim();
}

String _turkishSectionPhrase(String suffix, {required bool capitalize}) {
  final lower = suffix.toLowerCase();
  final base = switch (lower) {
    'da' || 'de' || 'ta' || 'te' => 'bu bölümde',
    'dan' || 'den' || 'tan' || 'ten' => 'bu bölümden',
    'ın' || 'in' || 'un' || 'ün' || 'nın' || 'nin' => 'bu bölümün',
    'daki' || 'deki' || 'taki' || 'teki' => 'bu bölümdeki',
    _ => 'bu bölüm',
  };
  if (!capitalize) return base;
  return '${base[0].toUpperCase()}${base.substring(1)}';
}
