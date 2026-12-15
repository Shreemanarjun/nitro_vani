import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';

import '../theme.dart';
import '../vani_controller.dart';
import 'common.dart';
import 'waveform.dart';

// ---------------------------------------------------------------------------
// Recordings + replay card
// ---------------------------------------------------------------------------

class RecordingsCard extends StatelessWidget {
  const RecordingsCard({super.key, required this.ctrl});
  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final files = ctrl.recordings.value;
      final isReplaying = ctrl.isReplaying.value;
      final isPaused = ctrl.isReplayPaused.value;
      final replayPath = ctrl.replayFilePath.value;
      final replayChunks = ctrl.replayChunksReceived.value;

      return Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionHeader(
                icon: Icons.library_music_outlined,
                title: 'Library',
                subtitle: 'Recordings and session replay',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${files.length}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      onPressed: ctrl.refreshRecordings,
                      icon: const Icon(Icons.refresh, size: 18),
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Refresh',
                    ),
                  ],
                ),
              ),
              if (isReplaying && replayPath != null) ...[
                const SizedBox(height: 14),
                _ActiveReplayPanel(
                  ctrl: ctrl,
                  isPaused: isPaused,
                  replayPath: replayPath,
                  replayChunks: replayChunks,
                ),
              ],
              const SizedBox(height: 12),
              if (files.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 22,
                  ),
                  decoration: BoxDecoration(
                    color: context.vani.chartSurface.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Theme.of(
                        context,
                      ).colorScheme.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.queue_music_rounded,
                        size: 28,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'No recordings yet. Enable "Save file" and capture audio.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              else
                ...files.map(
                  (rec) => _RecordingTile(
                    recording: rec,
                    isCurrentlyReplaying:
                        replayPath == rec.file.path && isReplaying,
                    // Loads this recording's stored transcript into the
                    // workspace, then plays it.
                    onPlay: () => replayPath == rec.file.path && isReplaying
                        ? ctrl.stopReplay()
                        : ctrl.openRecording(rec.file.path),
                    onDelete: () => ctrl.deleteRecording(rec.file),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }
}

class _ActiveReplayPanel extends StatelessWidget {
  const _ActiveReplayPanel({
    required this.ctrl,
    required this.isPaused,
    required this.replayPath,
    required this.replayChunks,
  });

  final VaniController ctrl;
  final bool isPaused;
  final String replayPath;
  final int replayChunks;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            tokens.dataPrimary.withValues(alpha: 0.12),
            tokens.dataPrimary.withValues(alpha: 0.03),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.dataPrimary.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconTile(
                icon: isPaused ? Icons.pause : Icons.graphic_eq,
                color: tokens.dataPrimary,
                size: 34,
                filled: true,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fileName(replayPath),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '$replayChunks chunks',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Watch((context) {
                final rate = ctrl.replaySampleRate.value;
                final kb = (ctrl.replayFileBytes.value / 1024).round();
                return Text(
                  '${rate > 0 ? '$rate Hz · ' : ''}$kb KB',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                );
              }),
            ],
          ),
          const SizedBox(height: 10),
          Watch((context) {
            final flags = ctrl.replaySpeechFlags.value;
            final progress = ctrl.replayProgress.value;
            String segment = '';
            if (flags.isNotEmpty) {
              final idx = (progress * flags.length).floor().clamp(
                0,
                flags.length - 1,
              );
              segment = flags[idx] ? 'Speech segment' : 'Silence';
            }
            final status = isPaused
                ? 'Paused${segment.isEmpty ? '' : ' — $segment'}'
                : 'Playing${segment.isEmpty ? '' : ' — $segment'}';
            final statusColor = isPaused
                ? tokens.statusWarning
                : (segment == 'Silence' ? tokens.silence : tokens.statusGood);
            return Row(
              children: [
                Icon(
                  isPaused ? Icons.pause_circle : Icons.play_circle,
                  size: 15,
                  color: tokens.dataPrimary,
                ),
                const SizedBox(width: 6),
                Text(
                  status,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ],
            );
          }),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            decoration: BoxDecoration(
              color: scheme.surface.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.55),
              ),
            ),
            child: Watch(
              (context) => ReplayWaveformView(
                envelope: ctrl.replayEnvelope.value,
                speechFlags: ctrl.replaySpeechFlags.value,
                progress: ctrl.replayProgress.value,
                onSeek: ctrl.seekReplayToFraction,
                height: 42,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Watch((context) {
            String fmt(int ms) {
              final s = ms ~/ 1000;
              final tenths = (ms % 1000) ~/ 100;
              return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}.$tenths';
            }

            return Row(
              children: [
                Text(
                  fmt(ctrl.replayPositionMs.value),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const Spacer(),
                Text(
                  fmt(ctrl.replayDurationMs.value),
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            );
          }),
          const SizedBox(height: 8),
          Watch((context) {
            final fraction = ctrl.replaySpeechFraction.value;
            final speechPct = (fraction * 100).round();
            return SpeechRatioBar(
              speechFraction: fraction,
              speechLabel: 'Speech $speechPct%',
              silenceLabel: 'Silence ${100 - speechPct}%',
            );
          }),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Watch(
                (context) => Tooltip(
                  message: 'Playback speed',
                  child: InkWell(
                    onTap: ctrl.cycleReplaySpeed,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surface.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Text(
                        '${ctrl.replaySpeed.value}×',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 11.5,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              IconButton(
                onPressed: () => ctrl.skipReplay(-5000),
                icon: const Icon(Icons.replay_5),
                tooltip: 'Back 5 s',
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 2),
              IconButton.filled(
                onPressed: isPaused ? ctrl.resumeReplay : ctrl.pauseReplay,
                icon: Icon(isPaused ? Icons.play_arrow : Icons.pause),
                tooltip: isPaused ? 'Resume' : 'Pause',
                style: IconButton.styleFrom(
                  fixedSize: const Size(42, 42),
                  backgroundColor: tokens.dataPrimary,
                  foregroundColor: scheme.onPrimary,
                ),
              ),
              const SizedBox(width: 2),
              IconButton(
                onPressed: ctrl.stopReplay,
                icon: const Icon(Icons.stop_rounded),
                tooltip: 'Stop',
                color: tokens.statusCritical,
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 2),
              IconButton(
                onPressed: () => ctrl.skipReplay(5000),
                icon: const Icon(Icons.forward_5),
                tooltip: 'Forward 5 s',
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RecordingTile extends StatelessWidget {
  const _RecordingTile({
    required this.recording,
    required this.isCurrentlyReplaying,
    required this.onPlay,
    required this.onDelete,
  });

  final Recording recording;
  final bool isCurrentlyReplaying;
  final VoidCallback onPlay;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    final name = fileName(recording.file.path);
    final sizeKb = (recording.bytes / 1024).toStringAsFixed(1);
    final modified = recording.modified.toLocal();
    final timeLabel =
        '${modified.hour.toString().padLeft(2, '0')}:${modified.minute.toString().padLeft(2, '0')}:${modified.second.toString().padLeft(2, '0')}';

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPlay,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.fromLTRB(8, 7, 2, 7),
            decoration: BoxDecoration(
              color: isCurrentlyReplaying
                  ? tokens.dataPrimary.withValues(alpha: 0.08)
                  : tokens.chartSurface.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isCurrentlyReplaying
                    ? tokens.dataPrimary.withValues(alpha: 0.3)
                    : scheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: Row(
              children: [
                IconTile(
                  icon: isCurrentlyReplaying
                      ? Icons.equalizer
                      : Icons.audio_file_outlined,
                  color: isCurrentlyReplaying
                      ? tokens.dataPrimary
                      : scheme.onSurfaceVariant,
                  size: 34,
                  iconSize: 17,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (recording.hasTranscript) ...[
                            const SizedBox(width: 5),
                            Tooltip(
                              message: 'Has transcript — play to view it',
                              child: Icon(
                                Icons.subtitles,
                                size: 13,
                                color: tokens.dataPrimary,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$sizeKb KB  ·  $timeLabel',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: scheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(
                    isCurrentlyReplaying ? Icons.stop : Icons.play_arrow,
                    size: 19,
                  ),
                  color: tokens.dataPrimary,
                  visualDensity: VisualDensity.compact,
                  tooltip: isCurrentlyReplaying ? 'Stop' : 'Play',
                  onPressed: onPlay,
                ),
                IconButton(
                  icon: Icon(
                    Icons.delete_outline,
                    size: 18,
                    color: tokens.statusCritical,
                  ),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Delete',
                  onPressed: onDelete,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
