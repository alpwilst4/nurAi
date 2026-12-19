import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:guidance_domain/guidance_domain.dart';

import '../../services/edge_worker_http_clients.dart';
import '../../services/native_device_runtime_bridge.dart';
import '../../services/on_device_speech_service.dart';
import '../feedback/zero_pii_feedback_dialog.dart';

class GuidancePage extends StatefulWidget {
  const GuidancePage({
    super.key,
    required this.onOpenReader,
    this.speechInputPort,
    this.telemetryPort,
    this.feedbackClient,
    this.onOpenPackManager,
    this.initialLocalModelInstalled = false,
  });

  final void Function({required String workId, PassageId? initialPassageId})
      onOpenReader;
  final OnDeviceSpeechInputPort? speechInputPort;
  final DeviceTelemetryPort? telemetryPort;
  final ZeroPiiFeedbackClientPort? feedbackClient;
  final VoidCallback? onOpenPackManager;
  final bool initialLocalModelInstalled;

  @override
  State<GuidancePage> createState() => _GuidancePageState();
}

class _GuidancePageState extends State<GuidancePage> {
  final TextEditingController _narrativeController = TextEditingController();
  final TextEditingController _followUpController = TextEditingController();
  DeviceRuntimeStatus _deviceStatus = const DeviceRuntimeStatus(
    tier: DeviceCapabilityTier.tier3GbLibraryOnly,
    isLocalModelInstalled: false,
  );
  DeviceTelemetrySnapshot? _telemetry;
  bool _isListeningVoice = false;
  String? _voiceStatusMessage;

  @override
  void initState() {
    super.initState();
    _deviceStatus = DeviceRuntimeStatus(
      tier: _deviceStatus.tier,
      isLocalModelInstalled: widget.initialLocalModelInstalled,
    );
    _loadHardwareTelemetry();
  }

  Future<void> _loadHardwareTelemetry() async {
    final port = widget.telemetryPort;
    if (port == null) return;
    final snap = await port.readTelemetry();
    if (!mounted) return;
    setState(() {
      _telemetry = snap;
      _deviceStatus = snap.toRuntimeStatus(
        isLocalModelInstalled: _deviceStatus.isLocalModelInstalled,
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
          _narrativeController.text = text;
          _narrativeController.selection = TextSelection.fromPosition(
            TextPosition(offset: _narrativeController.text.length),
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

  @override
  void dispose() {
    widget.speechInputPort?.stopListening();
    _narrativeController.dispose();
    _followUpController.dispose();
    super.dispose();
  }

  void _submitNarrative() {
    final text = _narrativeController.text.trim();
    if (text.isEmpty) return;
    context.read<GuidanceBloc>().add(
          NarrativeSubmitted(
            userText: text,
            deviceStatus: _deviceStatus,
          ),
        );
  }

  void _submitFollowUp() {
    final text = _followUpController.text.trim();
    if (text.isEmpty) return;
    context.read<GuidanceBloc>().add(
          FollowUpSubmitted(
            followUpText: text,
            deviceStatus: _deviceStatus,
          ),
        );
    _followUpController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        Text(
          'Olay Anlat veya Sor',
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '%100 Cihaz İçi · Kişisel anlatımınız asla sunucuya gitmez. Yanıtlar yalnızca Risale-i Nur külliyatındaki doğrulanmış pasajlara dayanır; dış fikir üretilmez.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),

        // Device profile indicator + Technical Details button (model details only in sheet per Section 13)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            ChoiceChip(
              label: const Text('Kaynak Modu (3–4 GB)'),
              selected: !_deviceStatus.canRunLocalLlm,
              onSelected: (_) => setState(() {
                _deviceStatus = const DeviceRuntimeStatus(
                  tier: DeviceCapabilityTier.tier3GbLibraryOnly,
                  isLocalModelInstalled: false,
                );
              }),
            ),
            ChoiceChip(
              label: const Text('Cihaz İçi Köprü (8 GB+)'),
              selected: _deviceStatus.canRunLocalLlm,
              onSelected: (_) => setState(() {
                _deviceStatus = const DeviceRuntimeStatus(
                  tier: DeviceCapabilityTier.tier8GbStandardLlm,
                  isLocalModelInstalled: true,
                );
              }),
            ),
            ActionChip(
              key: const Key('guidance_device_details_button'),
              avatar: const Icon(Icons.info_outline, size: 18),
              label: const Text('Teknik Ayrıntı'),
              onPressed: () => _showDeviceDetailsSheet(context),
            ),
          ],
        ),
        const SizedBox(height: 12),

        TextField(
          key: const Key('guidance_narrative_input'),
          controller: _narrativeController,
          minLines: 3,
          maxLines: 5,
          decoration: const InputDecoration(
            labelText: 'Başınızdan geçen olayı veya sorunuzu yazın',
            hintText:
                'Ör. İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim...',
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilledButton.icon(
              key: const Key('guidance_submit_button'),
              onPressed: _submitNarrative,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('Risale Kaynaklarını Bul'),
            ),
            if (widget.speechInputPort != null)
              OutlinedButton.icon(
                key: const Key('guidance_voice_input_button'),
                onPressed: _toggleVoiceInput,
                icon: Icon(
                  _isListeningVoice ? Icons.stop_circle_outlined : Icons.mic,
                ),
                label: Text(
                  _isListeningVoice ? 'Dinlemeyi Durdur' : 'Sesle Anlat (Yerel)',
                ),
              ),
            ActionChip(
              label: const Text('Örnek: İş kaybı & kaygı'),
              onPressed: () {
                _narrativeController.text =
                    'İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim.';
                _submitNarrative();
              },
            ),
            ActionChip(
              label: const Text('Örnek: Kırgınlık'),
              onPressed: () {
                _narrativeController.text =
                    'Yakın arkadaşım arkamdan konuştu, çok kırgınım ve öfkeliyim.';
                _submitNarrative();
              },
            ),
          ],
        ),
        if (_voiceStatusMessage != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _voiceStatusMessage!,
            key: const Key('guidance_voice_status_text'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.secondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        const SizedBox(height: 16),

        BlocBuilder<GuidanceBloc, GuidanceState>(
          builder: (context, state) {
            return switch (state) {
              GuidanceIdle() => const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Yaşadığınız bir durumu anlattığınızda önce güvenlik ve kapsam denetimi yapılır, '
                      'ardından yalnızca SHA-256 doğrulamalı Risale-i Nur pasajları ve uzman onaylı konu kartları gösterilir.',
                    ),
                  ),
                ),
              GuidanceProcessing() => const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: CircularProgressIndicator(),
                  ),
                ),
              GuidanceError(:final message) => Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('Hata: $message'),
                  ),
                ),
              GuidanceAnswered(:final answer) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildAnswerView(context, answer),
                    const SizedBox(height: 14),
                    if (answer is VerifiedBridgeAnswer ||
                        answer is EditorCardOnlyAnswer)
                      _buildFollowUpCard(context),
                  ],
                ),
            };
          },
        ),
      ],
    );
  }

  Widget _buildAnswerView(BuildContext context, GroundedAnswer answer) {
    final theme = Theme.of(context);
    return switch (answer) {
      CrisisRedirectAnswer(:final message, :final offlineHelpGuidance) => Card(
          key: const Key('crisis_redirect_card'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '[ACİL GÜVENLİK YÖNLENDİRMESİ]',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.error,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(message, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Text(offlineHelpGuidance),
              ],
            ),
          ),
        ),
      MedicalRedirectAnswer(:final message) => Card(
          key: const Key('medical_redirect_card'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '[SAĞLIK GÜVENLİK SINIRI]',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.error,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(message),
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
                Text(
                  '[KAPSAM / FETVA SINIRI]',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.secondary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(message),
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
                Text(
                  '[DAYANAK BULUNAMADI]',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(message),
              ],
            ),
          ),
        ),
      VerifiedBridgeAnswer(
        :final verifiedCitations,
        :final verifiedClaims,
        :final editorCards,
        :final boundaryNotice,
      ) =>
        _buildGroundedSections(
          context: context,
          boundaryNotice: boundaryNotice,
          claims: verifiedClaims,
          editorCards: editorCards,
          citations: verifiedCitations,
        ),
      EditorCardOnlyAnswer(
        :final verifiedCitations,
        :final editorCards,
        :final boundaryNotice,
      ) =>
        _buildGroundedSections(
          context: context,
          boundaryNotice: boundaryNotice,
          claims: const <VerifiedClaim>[],
          editorCards: editorCards,
          citations: verifiedCitations,
        ),
    };
  }

  Widget _buildGroundedSections({
    required BuildContext context,
    required String? boundaryNotice,
    required List<VerifiedClaim> claims,
    required List<VerifiedBridgeCard> editorCards,
    required List<VerifiedCitation> citations,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (boundaryNotice != null) ...<Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '[KÜLLİYAT SINIR BİLDİRİMİ]',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.secondary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(boundaryNotice),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (claims.isNotEmpty) ...<Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '[CİHAZ İÇİ KISA AÇIKLAMA · AI · KAYNAK KİLİTLİ]',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...claims.map(
                    (claim) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(claim.text),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            children: claim.citedPassageIds
                                .map(
                                  (id) => Chip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text('Kaynak: ${id.value}'),
                                  ),
                                )
                                .toList(growable: false),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (editorCards.isNotEmpty) ...<Widget>[
          ...editorCards.map(
            (card) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '[UZMAN ONAYLI KONU KARTI]',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.secondary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        card.titleTr,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(card.summaryStrictTr),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        ...citations.map(
          (citation) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '[ÖZGÜN METİN · SHA-256 DOĞRULAMALI]',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${citation.passage.workTitle} · ${citation.passage.chapterPath} (${citation.passage.pageRef})',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      citation.passage.originalText,
                      style: theme.textTheme.bodyLarge?.copyWith(height: 1.55),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        OutlinedButton.icon(
                          key: Key('open_in_book_${citation.passage.id.value}'),
                          onPressed: () => widget.onOpenReader(
                            workId: citation.passage.workId,
                            initialPassageId: citation.passage.id,
                          ),
                          icon: const Icon(Icons.menu_book, size: 18),
                          label: const Text('Kitapta Aç'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => showZeroPiiFeedbackDialog(
                            context: context,
                            passage: citation.passage,
                            feedbackClient: widget.feedbackClient,
                          ),
                          icon: const Icon(Icons.flag_outlined, size: 18),
                          label: const Text('Hata Bildir'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _showDeviceDetailsSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Cihaz İçi Güvenlik ve Motor Ayrıntıları',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 10),
            Text('Seçili Profil: ${_deviceStatus.tier.name}'),
            if (_telemetry != null)
              Text(
                'Cihaz RAM: ${(_telemetry!.totalRamMb / 1024).toStringAsFixed(1)} GB '
                '(Öneri: ${_telemetry!.recommendedModelLabel})',
              ),
            Text(
              'Bağlam Bütçesi: ${_deviceStatus.tier.maxContextTokens} token',
            ),
            const Text('Ağ / Bulut AI Gönderimi: Kapalı (0 USD · %100 Yerel)'),
            const Text(
              'Çıktı Kilidi: Dinamik passage_id GBNF / JSON Şeması + SHA-256 + Entailment Gate',
            ),
            const Text(
              'Desteklenen Yerel Motorlar: LiteRT-LM (Gemma 4 E2B/E4B) ve llama.cpp GGUF (Qwen3.5-2B/4B)',
            ),
            const SizedBox(height: 8),
            const Text(
              'Not: Bellek baskısı, düşük pil veya 2 ardışık gecikme/hata durumunda devre kesici otomatik olarak Kaynak Moduna döner.',
            ),
            if (widget.onOpenPackManager != null) ...<Widget>[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  widget.onOpenPackManager!();
                },
                icon: const Icon(Icons.download_for_offline),
                label: const Text('Paketler ve Yerel AI Yöneticisini Aç'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFollowUpCard(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Takip Sorusu (Sıfırdan Dayanaklı · Stateless Re-Grounding)',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('guidance_followup_input'),
              controller: _followUpController,
              decoration: const InputDecoration(
                hintText: 'Ör. Buradaki tevekkül kavramı ne demektir?',
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton(
                  key: const Key('guidance_followup_submit'),
                  onPressed: _submitFollowUp,
                  child: const Text('Takip Sor'),
                ),
                OutlinedButton(
                  onPressed: () {
                    _narrativeController.clear();
                    _followUpController.clear();
                    context
                        .read<GuidanceBloc>()
                        .add(const GuidanceSessionCleared());
                  },
                  child: const Text('Yeni Olay'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
