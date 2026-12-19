import 'package:audio_domain/audio_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../theme/responsive_layout.dart';

/// Accessible mini audio player shown above Bottom NavigationBar only while audio is active (PDF Section 13).
class MiniAudioPlayerBar extends StatelessWidget {
  const MiniAudioPlayerBar({
    super.key,
    required this.audioPort,
  });

  final AudioPlaybackPort audioPort;

  static const List<double> _speedSteps = <double>[0.75, 1.0, 1.25, 1.5, 2.0];

  void _cycleSpeed(double current) {
    final idx = _speedSteps.indexWhere((s) => (s - current).abs() < 0.05);
    final next = _speedSteps[(idx + 1) % _speedSteps.length];
    audioPort.setPlaybackSpeed(next);
  }

  void _cycleSleepTimer(SleepTimerOption current) {
    final options = SleepTimerOption.values;
    final next = options[(options.indexOf(current) + 1) % options.length];
    audioPort.setSleepTimer(next);
  }

  String _sleepLabel(SleepTimerOption option) {
    return switch (option) {
      SleepTimerOption.off => 'Uyku: Kapalı',
      SleepTimerOption.minutes15 => '15 dk',
      SleepTimerOption.minutes30 => '30 dk',
      SleepTimerOption.minutes60 => '60 dk',
      SleepTimerOption.endOfChapter => 'Bölüm sonu',
    };
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AudioPlaybackState>(
      stream: audioPort.stateStream,
      initialData: audioPort.currentState,
      builder: (context, snapshot) {
        final state = snapshot.data ?? const AudioPlaybackState();
        if (!state.hasActiveSession && state.statusNotice == null) {
          return const SizedBox.shrink();
        }

        final theme = Theme.of(context);
        final layout = AppResponsive.of(context);
        return Material(
          key: const Key('mini_audio_player_bar'),
          color: theme.colorScheme.surfaceContainerHighest,
          elevation: 2,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: layout.isExtraCompact ? 8 : 12,
              vertical: layout.isShortViewport ? 4 : 8,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final titleMaxWidth =
                    (constraints.maxWidth * 0.46).clamp(108.0, 320.0);
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (state.statusNotice != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          state.statusNotice!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (state.activeTrack != null)
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          IconButton(
                            key: const Key('mini_player_play_pause'),
                            tooltip: state.isPlaying ? 'Duraklat' : 'Oynat',
                            onPressed: audioPort.togglePlayPause,
                            icon: Icon(
                              state.isPlaying
                                  ? Icons.pause_circle
                                  : Icons.play_circle,
                              size: 30,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          IconButton(
                            key: const Key('mini_player_rewind_15'),
                            tooltip: '15 saniye geri',
                            onPressed: audioPort.rewind15Seconds,
                            icon: const Icon(Icons.replay_10),
                          ),
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: titleMaxWidth),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  state.activeTrack!.chapterPath,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                Text(
                                  '${state.activeTrack!.narratorName} · ${state.activeTrack!.bitrateKbps} kb/sn',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall,
                                ),
                              ],
                            ),
                          ),
                          ActionChip(
                            key: const Key('mini_player_speed_chip'),
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '${state.playbackSpeed.toStringAsFixed(2)}x',
                            ),
                            onPressed: () => _cycleSpeed(state.playbackSpeed),
                          ),
                          ActionChip(
                            key: const Key('mini_player_sleep_chip'),
                            visualDensity: VisualDensity.compact,
                            label: Text(_sleepLabel(state.sleepTimer)),
                            onPressed: () => _cycleSleepTimer(state.sleepTimer),
                          ),
                          IconButton(
                            key: const Key('mini_player_close'),
                            tooltip: 'Oynatıcıyı kapat',
                            onPressed: audioPort.stop,
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}
