import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:guidance_domain/guidance_domain.dart';

/// Calm, transparent waiting bubble showing real retrieved Risale-i Nur works,
/// rotating warm Turkish status messages, elapsed time, and an adaptive ETA bar.
class CompanionThinkingBubble extends StatefulWidget {
  const CompanionThinkingBubble({
    super.key,
    required this.stage,
    required this.estimatedSeconds,
    this.matchedWorkTitles = const <String>[],
    this.matchedPassageCount = 0,
    this.isCloudProvider = false,
    this.isFollowUp = false,
    this.reasoningEffort = ReasoningEffort.medium,
  });

  final GuidanceProgressStage stage;
  final int estimatedSeconds;
  final List<String> matchedWorkTitles;
  final int matchedPassageCount;
  final bool isCloudProvider;
  final bool isFollowUp;
  final ReasoningEffort reasoningEffort;

  @override
  State<CompanionThinkingBubble> createState() =>
      _CompanionThinkingBubbleState();
}

class _CompanionThinkingBubbleState extends State<CompanionThinkingBubble> {
  Timer? _timer;
  int _elapsedSeconds = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsedSeconds++);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _currentStatusMessage() {
    if (widget.stage == GuidanceProgressStage.searching &&
        _elapsedSeconds < 3) {
      return widget.isFollowUp
          ? 'Önceki konunun devam bölümlerini ve yeni kaynakları tarıyorum...'
          : 'Anlattıklarını dikkatle okuyorum, külliyatta ilgili bölümlere bakıyorum...';
    }

    if (_elapsedSeconds < 8) {
      if (widget.matchedWorkTitles.isNotEmpty) {
        final previewWorks = widget.matchedWorkTitles.take(2).join(', ');
        final count = widget.matchedPassageCount;
        if (count > 0) {
          return '$previewWorks başta olmak üzere ilgili $count bölümü buldum; yanıtı hazırlıyorum...';
        }
        return '$previewWorks bölümlerini buldum; senin için yanıtı hazırlıyorum...';
      }
      return 'İlgili Risale-i Nur pasajlarını buldum; senin için yanıtı derliyorum...';
    }

    if (_elapsedSeconds < 14) {
      return 'Bediüzzaman Said Nursî Hazretleri\'nin bu konudaki bakışını günümüzün sade Türkçesiyle düzenliyorum...';
    }

    if (_elapsedSeconds < 22) {
      if (widget.reasoningEffort == ReasoningEffort.high ||
          widget.reasoningEffort == ReasoningEffort.extraHigh) {
        return widget.isCloudProvider
            ? 'Derin düşünme (${_effortBadgeLabel()}) açık olduğu için kapsamlı bir yanıt hazırlanıyor...'
            : 'Derin anlatım (${_effortBadgeLabel()}) cihaz içinde tamamen gizli hazırlandığı için biraz uzun sürebiliyor...';
      }
      return widget.isCloudProvider
          ? 'Yanıtın son hâlini hazırlıyorum, birkaç saniye içinde burada olacak...'
          : 'Cihaz içinde tamamen gizli çalıştığı için biraz uzun sürebiliyor, neredeyse hazır...';
    }

    return 'Son doğrulamaları ve kaynak kontrollerini yapıyorum, birkaç saniye içinde geliyor...';
  }

  String _effortBadgeLabel() {
    return switch (widget.reasoningEffort) {
      ReasoningEffort.instant => 'Instant',
      ReasoningEffort.medium => 'Medium',
      ReasoningEffort.high => 'High',
      ReasoningEffort.extraHigh => 'Extra High',
    };
  }

  String _etaLabel() {
    final est = widget.estimatedSeconds.clamp(3, 90);
    if (_elapsedSeconds == 0) {
      return 'Tahmini ~$est sn';
    }
    if (_elapsedSeconds <= est + 3) {
      return 'Tahmini ~$est sn · $_elapsedSeconds sn geçti';
    }
    return 'Biraz uzun sürüyor · $_elapsedSeconds sn geçti';
  }

  double _smoothProgress() {
    final denom = (widget.estimatedSeconds.clamp(3, 90) + 4).toDouble();
    final raw = (_elapsedSeconds + 1) / denom;
    return raw.clamp(0.08, 0.92);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final message = _currentStatusMessage();

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Card(
          key: const Key('companion_thinking_bubble'),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(4),
              topRight: Radius.circular(18),
              bottomLeft: Radius.circular(18),
              bottomRight: Radius.circular(18),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    CircleAvatar(
                      radius: 13,
                      backgroundColor: theme.colorScheme.primaryContainer,
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.primary,
                        ),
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
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer
                            .withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _effortBadgeLabel(),
                        key: const Key('thinking_effort_badge'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      _etaLabel(),
                      key: const Key('thinking_eta_text'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  child: Align(
                    key: ValueKey<String>(message),
                    alignment: Alignment.centerLeft,
                    child: Text(
                      message,
                      key: const Key('thinking_status_message'),
                      style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                    ),
                  ),
                ),
                if (widget.matchedWorkTitles.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: widget.matchedWorkTitles
                        .take(3)
                        .map(
                          (title) => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.secondaryContainer
                                  .withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.menu_book_outlined,
                                  size: 13,
                                  color: theme.colorScheme.secondary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  title,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.secondary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                        .toList(growable: false),
                  ),
                ],
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    minHeight: 4,
                    value: _smoothProgress(),
                    backgroundColor: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
