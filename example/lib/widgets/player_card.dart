import 'dart:io';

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
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SectionHeader(
                    icon: Icons.library_music_outlined,
                    title: 'Recordings',
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: ctrl.refreshRecordings,
                    icon: const Icon(Icons.refresh, size: 20),
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Refresh',
                  ),
                ],
              ),

              // Active replay bar
              if (isReplaying && replayPath != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            isPaused ? Icons.pause_circle : Icons.play_circle,
                            color: Theme.of(context).colorScheme.primary,
                            size: 18,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              replayPath.split('/').last,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '$replayChunks chunks',
                            style: TextStyle(
                              fontSize: 11,
                              color: Theme.of(context).hintColor,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      // File facts + explicit playback status ("what am I
                      // hearing right now") in plain text.
                      Watch((context) {
                        final rate = ctrl.replaySampleRate.value;
                        final kb =
                            (ctrl.replayFileBytes.value / 1024).round();
                        final flags = ctrl.replaySpeechFlags.value;
                        final progress = ctrl.replayProgress.value;
                        String segment = '';
                        if (flags.isNotEmpty) {
                          final idx = (progress * flags.length)
                              .floor()
                              .clamp(0, flags.length - 1);
                          segment =
                              flags[idx] ? 'Speech segment' : 'Silence';
                        }
                        final tokens = context.vani;
                        final status = isPaused
                            ? 'Paused${segment.isEmpty ? '' : ' — $segment'}'
                            : 'Playing${segment.isEmpty ? '' : ' — $segment'}';
                        final statusColor = isPaused
                            ? tokens.statusWarning
                            : (segment == 'Silence'
                                ? tokens.silence
                                : tokens.statusGood);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${rate > 0 ? '$rate Hz · mono · ' : ''}$kb KB',
                              style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              status,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: statusColor,
                              ),
                            ),
                          ],
                        );
                      }),
                      const SizedBox(height: 8),
                      // Player: scrubbable waveform (tap/drag to seek) with
                      // VAD tint — grey buckets are silence. Envelope + VAD
                      // come from the C++ processor; position from the
                      // native replayPositionMs getter.
                      Watch(
                        (context) => ReplayWaveformView(
                          envelope: ctrl.replayEnvelope.value,
                          speechFlags: ctrl.replaySpeechFlags.value,
                          progress: ctrl.replayProgress.value,
                          onSeek: ctrl.seekReplayToFraction,
                        ),
                      ),
                      const SizedBox(height: 4),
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
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            const Spacer(),
                            Text(
                              fmt(ctrl.replayDurationMs.value),
                              style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).hintColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        );
                      }),
                      const SizedBox(height: 6),
                      // Whole-file speech share from the C++ VAD.
                      Watch((context) {
                        final fraction = ctrl.replaySpeechFraction.value;
                        final speechPct = (fraction * 100).round();
                        return SpeechRatioBar(
                          speechFraction: fraction,
                          speechLabel: 'Speech $speechPct%',
                          silenceLabel: 'Silence ${100 - speechPct}%',
                        );
                      }),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Watch(
                            (context) => TextButton(
                              onPressed: ctrl.cycleReplaySpeed,
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                              child: Text(
                                '${ctrl.replaySpeed.value}×',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => ctrl.skipReplay(-5000),
                            icon: const Icon(Icons.replay_5),
                            tooltip: 'Back 5 s',
                            visualDensity: VisualDensity.compact,
                          ),
                          const SizedBox(width: 4),
                          IconButton.filled(
                            onPressed: isPaused
                                ? ctrl.resumeReplay
                                : ctrl.pauseReplay,
                            icon: Icon(
                              isPaused ? Icons.play_arrow : Icons.pause,
                            ),
                            tooltip: isPaused ? 'Resume' : 'Pause',
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            onPressed: ctrl.stopReplay,
                            icon: const Icon(Icons.stop),
                            tooltip: 'Stop',
                            color: context.vani.statusCritical,
                            visualDensity: VisualDensity.compact,
                          ),
                          const SizedBox(width: 4),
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
                ),
              ],

              const SizedBox(height: 8),

              if (files.isEmpty)
                 Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'No recordings yet. Enable "Save file" and capture audio.',
                    style: TextStyle(color: Theme.of(context).hintColor),
                  ),
                )
              else
                ...files.map(
                  (file) => _RecordingTile(
                    file: file,
                    isCurrentlyReplaying:
                        replayPath == file.path && isReplaying,
                    hasTranscript: ctrl.hasStoredTranscript(file.path),
                    // Loads this recording's stored transcript into the
                    // workspace, then plays it.
                    onPlay: () => ctrl.openRecording(file.path),
                    onDelete: () => ctrl.deleteRecording(file),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }
}

class _RecordingTile extends StatelessWidget {
  const _RecordingTile({
    required this.file,
    required this.isCurrentlyReplaying,
    required this.hasTranscript,
    required this.onPlay,
    required this.onDelete,
  });

  final File file;
  final bool isCurrentlyReplaying;
  final bool hasTranscript;
  final VoidCallback onPlay;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final name = file.path.split('/').last;
    final stat = file.statSync();
    final sizeKb = (stat.size / 1024).toStringAsFixed(1);
    final modified = stat.modified.toLocal();
    final timeLabel =
        '${modified.hour.toString().padLeft(2, '0')}:${modified.minute.toString().padLeft(2, '0')}:${modified.second.toString().padLeft(2, '0')}';

    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        isCurrentlyReplaying ? Icons.equalizer : Icons.audio_file,
        color: isCurrentlyReplaying
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).hintColor,
      ),
      title: Row(
        children: [
          Flexible(child: Text(name, style: const TextStyle(fontSize: 13))),
          if (hasTranscript) ...[
            const SizedBox(width: 6),
            Tooltip(
              message: 'Has transcript — play to view it',
              child: Icon(Icons.subtitles,
                  size: 14, color: context.vani.dataPrimary),
            ),
          ],
        ],
      ),
      subtitle: Text(
        '$sizeKb KB  ·  $timeLabel',
        style: const TextStyle(fontSize: 11),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: Icon(
              isCurrentlyReplaying ? Icons.stop : Icons.play_arrow,
              color: Theme.of(context).colorScheme.primary,
            ),
            visualDensity: VisualDensity.compact,
            tooltip: isCurrentlyReplaying ? 'Stop' : 'Play',
            onPressed: onPlay,
          ),
          IconButton(
            icon: Icon(
              Icons.delete_outline,
              color: context.vani.statusCritical,
            ),
            visualDensity: VisualDensity.compact,
            tooltip: 'Delete',
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}
