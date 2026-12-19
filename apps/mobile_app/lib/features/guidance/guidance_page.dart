import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:guidance_domain/guidance_domain.dart';

import '../../services/edge_worker_http_clients.dart';
import '../../services/native_device_runtime_bridge.dart';
import '../../services/on_device_speech_service.dart';
import '../../services/passage_plain_turkish_explainer.dart';
import '../../theme/app_theme.dart';
import '../common/plain_turkish_explanation_box.dart';
import '../feedback/zero_pii_feedback_dialog.dart';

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
      prompt: 'Hastalığım yüzünden sabrım tükeniyor, nasıl bakmalıyım?',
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
      title: 'Kavram sorusu: Tevekkül',
      prompt: 'Risale-i Nur\'da tevekkül kavramı ne demektir?',
      icon: Icons.auto_stories_outlined,
    ),
  ];

  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  final List<_GuidanceTurn> _turns = <_GuidanceTurn>[];
  final Map<String, PlainTurkishExplanation> _explanations =
      <String, PlainTurkishExplanation>{};
  final Set<String> _loadingExplanations = <String>{};
  final Set<String> _expandedFullPassages = <String>{};

  late DeviceRuntimeStatus _deviceStatus;
  bool _isListeningVoice = false;
  String? _voiceStatusMessage;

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
  }

  @override
  void dispose() {
    widget.pendingPromptListenable?.removeListener(_onPendingPromptChanged);
    widget.speechInputPort?.stopListening();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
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

    setState(() {
      _turns
        ..clear()
        ..add(_GuidanceTurn(question: trimmed, isPending: true));
      _inputController.clear();
    });

    context.read<GuidanceBloc>().add(
          NarrativeSubmitted(
            userText: trimmed,
            deviceStatus: _deviceStatus,
          ),
        );
    _scrollToBottom();
  }

  void _submitMessage([String? overrideText, FollowUpIntent? explicitIntent]) {
    final text = (overrideText ?? _inputController.text).trim();
    if (text.isEmpty) return;

    final useFollowUp = explicitIntent != null || _hasGroundedHistory;
    setState(() {
      _turns.add(_GuidanceTurn(question: text, isPending: true));
      _inputController.clear();
    });

    final bloc = context.read<GuidanceBloc>();
    if (useFollowUp) {
      bloc.add(
        FollowUpSubmitted(
          followUpText: text,
          deviceStatus: _deviceStatus,
          explicitIntent: explicitIntent,
        ),
      );
    } else {
      bloc.add(
        NarrativeSubmitted(
          userText: text,
          deviceStatus: _deviceStatus,
        ),
      );
    }
    _scrollToBottom();
  }

  void _resetChat() {
    setState(() {
      _turns.clear();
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
        if (_turns.isNotEmpty) {
          setState(() => _turns.clear());
        }
      case GuidanceProcessing():
        break;
      case GuidanceAnswered(:final answer):
        setState(() {
          if (_turns.isNotEmpty && _turns.last.isPending) {
            _turns[_turns.length - 1] = _turns.last.copyWith(
              answer: answer,
              isPending: false,
            );
          } else {
            _turns.add(_GuidanceTurn(question: '', answer: answer));
          }
        });
        _scrollToBottom();
        final citations = _extractCitations(answer);
        if (citations.isNotEmpty) {
          _autoExplainCitations(citations, answer: answer);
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
    }
  }

  List<VerifiedCitation> _extractCitations(GroundedAnswer answer) {
    return switch (answer) {
      VerifiedBridgeAnswer(:final verifiedCitations) => verifiedCitations,
      EditorCardOnlyAnswer(:final verifiedCitations) => verifiedCitations,
      _ => const <VerifiedCitation>[],
    };
  }

  Future<void> _autoExplainCitations(
    List<VerifiedCitation> citations, {
    GroundedAnswer? answer,
  }) async {
    final explainer = widget.explainer;
    if (explainer == null) return;

    // On decomposed elaboration/moreSources/simplify turns, each top passage already
    // carries a verified per-passage summary claim — reuse it immediately with offline
    // lexicon glosses to avoid redundant sequential local LLM calls.
    final prefilledByPassageId = <String, String>{};
    if (answer case VerifiedBridgeAnswer(
      :final verifiedClaims,
      :final responseIntent,
    ) when responseIntent != FollowUpIntent.standard) {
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

    final useAi = _deviceStatus.canRunLocalLlm;
    // Automatically explain top 2 remaining passages with local AI (keeps Metal response fast),
    // or all passages when running instant offline lexicon mode.
    final remaining = citations
        .where((c) => !prefilledByPassageId.containsKey(c.passage.id.value))
        .toList(growable: false);
    if (remaining.isEmpty) return;

    final autoCount = useAi
        ? (prefilledByPassageId.isNotEmpty
            ? 0
            : (remaining.length < 2 ? remaining.length : 2))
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
    final useAi = _deviceStatus.canRunLocalLlm;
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
                        isProcessing: isProcessing,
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Risale-i Nur\'a Sor',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '%100 cihaz içi · yalnızca doğrulanmış kaynaklar',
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
              tooltip: 'Ayarlar',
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
            padding: const EdgeInsets.all(18),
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
                    Text(
                      'Nasıl çalışır?',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Yaşadığınız bir durumu veya merak ettiğiniz bir kavramı sade dille yazın. '
                  'Külliyattan ilgili pasajlar bulunur; her pasajın altında anlaşılır günümüz Türkçesi '
                  'açıklaması ve önemli kavramların anlamları gösterilir.',
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Örnek sorular',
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
    required bool isProcessing,
  }) {
    return ListView.separated(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      itemCount: _turns.length,
      separatorBuilder: (_, __) => const SizedBox(height: 18),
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
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(16),
                        topRight: Radius.circular(16),
                        bottomLeft: Radius.circular(16),
                        bottomRight: Radius.circular(4),
                      ),
                    ),
                    child: Text(
                      turn.question,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onPrimaryContainer,
                        height: 1.48,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (turn.isPending)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: <Widget>[
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'İlgili pasajlar bulunuyor ve cevap hazırlanıyor...',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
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
        :final boundaryNotice,
        :final responseIntent,
      ) =>
        _buildGroundedSections(
          context: context,
          theme: theme,
          boundaryNotice: boundaryNotice,
          claims: verifiedClaims,
          editorCards: editorCards,
          citations: verifiedCitations,
          responseIntent: responseIntent,
          showQuickFollowUps: showQuickFollowUps,
        ),
      EditorCardOnlyAnswer(
        :final verifiedCitations,
        :final editorCards,
        :final boundaryNotice,
        :final responseIntent,
      ) =>
        _buildGroundedSections(
          context: context,
          theme: theme,
          boundaryNotice: boundaryNotice,
          claims: const <VerifiedClaim>[],
          editorCards: editorCards,
          citations: verifiedCitations,
          responseIntent: responseIntent,
          showQuickFollowUps: showQuickFollowUps,
        ),
    };
  }

  Widget _buildGroundedSections({
    required BuildContext context,
    required ThemeData theme,
    required String? boundaryNotice,
    required List<VerifiedClaim> claims,
    required List<VerifiedBridgeCard> editorCards,
    required List<VerifiedCitation> citations,
    required FollowUpIntent responseIntent,
    required bool showQuickFollowUps,
  }) {
    final passageById = <String, Passage>{
      for (final c in citations) c.passage.id.value: c.passage,
    };
    final summaryHeading = switch (responseIntent) {
      FollowUpIntent.elaborate => 'Detaylı Açıklama',
      FollowUpIntent.moreSources => 'Farklı Kaynaklardan Ek Pasajlar',
      FollowUpIntent.simplify => 'Daha Sade Anlatım',
      FollowUpIntent.standard =>
        claims.isNotEmpty ? 'Kısa Cevap' : 'Konu Özeti',
    };
    final citationsHeading = switch (responseIntent) {
      FollowUpIntent.elaborate => 'Devam ve Ek Pasajlar (${citations.length})',
      FollowUpIntent.moreSources => 'Yeni Kaynak Pasajlar (${citations.length})',
      _ => 'Kaynak Pasajlar (${citations.length})',
    };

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

        // 1. Direct, clear modern Turkish answer / topic summary
        if (claims.isNotEmpty || editorCards.isNotEmpty) ...<Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.auto_awesome_rounded,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        summaryHeading,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (claims.isNotEmpty)
                    ...claims.map(
                      (claim) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              claim.text,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                height: 1.58,
                              ),
                            ),
                            if (claim.citedPassageIds.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: claim.citedPassageIds.map((id) {
                                  final cited = passageById[id.value];
                                  final label = cited != null
                                      ? '${cited.workTitle} · ${cited.chapterPath}'
                                      : id.value;
                                  return ActionChip(
                                    visualDensity: VisualDensity.compact,
                                    avatar: const Icon(
                                      Icons.menu_book_outlined,
                                      size: 14,
                                    ),
                                    label: Text(
                                      label,
                                      style: theme.textTheme.labelSmall,
                                    ),
                                    onPressed: cited == null
                                        ? null
                                        : () => widget.onOpenReader(
                                              workId: cited.workId,
                                              initialPassageId: cited.id,
                                              langCode: _inferLangCode(
                                                cited.editionId,
                                              ),
                                            ),
                                  );
                                }).toList(growable: false),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  if (editorCards.isNotEmpty) ...<Widget>[
                    if (claims.isNotEmpty) const Divider(height: 20),
                    ...editorCards.map(
                      (card) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              card.titleTr,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              card.summaryStrictTr,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                height: 1.55,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],

        // 2. Verbatim Risale-i Nur citations + Plain Modern Turkish explanation right below each
        if (citations.isNotEmpty) ...<Widget>[
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 8),
            child: Text(
              citationsHeading,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.outline,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ...citations.map(
            (citation) => _buildCitationCard(context, theme, citation),
          ),
        ],

        if (showQuickFollowUps) ...<Widget>[
          const SizedBox(height: 4),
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
                label: const Text('Başka pasajlar göster'),
                onPressed: () => _submitMessage(
                  'Başka pasajlar gösterir misin?',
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
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // Clean work + chapter header + Open in Book button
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
              const SizedBox(height: 10),

              // Verbatim Risale-i Nur quote (never mutated)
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
                      style: theme.textTheme.bodyLarge?.copyWith(height: 1.62),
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

              // Immediately below the original passage: Plain Modern Turkish explanation
              if (widget.explainer != null) ...<Widget>[
                const SizedBox(height: 12),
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

              const SizedBox(height: 6),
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
                        ? 'Bir durum anlatın veya soru sorun...'
                        : 'Devam sorusu yazın...',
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
