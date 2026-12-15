import 'package:flutter/material.dart';
import 'package:nitro_vani/nitro_vani.dart' as plugin;
import 'package:signals_flutter/signals_flutter.dart';

import '../theme.dart';
import '../vani_controller.dart';
import 'common.dart';
import 'model_picker.dart';
import 'transcript_view.dart';
import 'waveform.dart';

// ---------------------------------------------------------------------------
// Capture card
// ---------------------------------------------------------------------------

class RecorderCard extends StatelessWidget {
  const RecorderCard({
    super.key,
    required this.ctrl,
    this.showInlineTranscript = true,
  });

  final VaniController ctrl;
  final bool showInlineTranscript;

  static const _sampleRates = [8000, 16000, 44100, 48000];

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader(
              icon: Icons.graphic_eq,
              title: 'Recorder',
              subtitle: 'Pick an input, capture audio, and monitor levels.',
            ),
            const SizedBox(height: 16),
            _ModelPanel(ctrl: ctrl),
            const SizedBox(height: 14),
            Watch((context) {
              final capturing = ctrl.isCapturing.value;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Watch((context) {
                    final devices = ctrl.inputDevices.value;
                    if (devices == null || devices.ids.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    final selected = ctrl.selectedInputDevice.value;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: DropdownButtonFormField<String>(
                        initialValue: selected,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Microphone',
                          prefixIcon: Icon(Icons.mic_none, size: 18),
                          prefixIconConstraints: BoxConstraints(
                            minWidth: 38,
                            minHeight: 18,
                          ),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem(
                            value: '',
                            child: Text('System default'),
                          ),
                          for (var i = 0; i < devices.ids.length; i++)
                            DropdownMenuItem(
                              value: devices.ids[i],
                              child: Text(
                                devices.names[i],
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: capturing
                            ? null
                            : (v) => ctrl.selectInputDevice(v ?? ''),
                      ),
                    );
                  }),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: ctrl.selectedSampleRate.value,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Sample rate',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          items: _sampleRates
                              .map(
                                (r) => DropdownMenuItem(
                                  value: r,
                                  child: Text('$r Hz'),
                                ),
                              )
                              .toList(),
                          onChanged: capturing
                              ? null
                              : (v) {
                                  if (v != null) {
                                    ctrl.selectedSampleRate.value = v;
                                  }
                                },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Watch((context) {
                          final saveFile = ctrl.saveToFile.value;
                          return Container(
                            height: 48,
                            padding: const EdgeInsets.only(left: 10, right: 4),
                            decoration: BoxDecoration(
                              color: context.vani.chartSurface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: Theme.of(context)
                                    .colorScheme
                                    .outlineVariant
                                    .withValues(alpha: 0.9),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.save_alt,
                                  size: 15,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    'Save file',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: 42,
                                  height: 30,
                                  child: FittedBox(
                                    fit: BoxFit.contain,
                                    child: Switch(
                                      value: saveFile,
                                      onChanged: capturing
                                          ? null
                                          : (v) => ctrl.saveToFile.value = v,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                      ),
                    ],
                  ),
                ],
              );
            }),
            const SizedBox(height: 14),
            Watch((context) {
              final capturing = ctrl.isCapturing.value;
              final paused = ctrl.isCapturePaused.value;
              final filePath = ctrl.recordingFilePath.value;
              final chunks = ctrl.pcmChunksReceived.value;

              if (!capturing) {
                final busy =
                    ctrl.isLoading.value ||
                    ctrl.switchingModelLabel.value != null;
                final granted =
                    ctrl.permissionStatus.value ==
                    plugin.MicPermissionStatus.granted;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    NoticeBox(
                      icon: granted
                          ? Icons.check_circle_outline
                          : Icons.info_outline,
                      color: granted ? context.vani.statusGood : null,
                      message: granted
                          ? 'Microphone ready — choose an input and start your session.'
                          : 'Check microphone permission before recording.',
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: busy ? null : ctrl.startCapture,
                        icon: const Icon(Icons.fiber_manual_record, size: 18),
                        label: const Text(
                          'Start Capture',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Live status row
                  Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: paused
                              ? context.vani.statusWarning
                              : context.vani.statusCritical,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        paused ? 'Paused' : 'Recording…',
                        style: TextStyle(
                          color: paused
                              ? context.vani.statusWarning
                              : context.vani.statusCritical,
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '$chunks chunks',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Watch((context) {
                    final elapsed = ctrl.recordingSeconds.value;
                    String clock(double secs) {
                      final m = secs ~/ 60;
                      final s = (secs % 60).toStringAsFixed(1).padLeft(4, '0');
                      return '$m:$s';
                    }

                    return Column(
                      children: [
                        Text(
                          'ELAPSED',
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.1,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          clock(elapsed),
                          style: const TextStyle(
                            fontSize: 40,
                            fontWeight: FontWeight.w300,
                            height: 1.05,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    );
                  }),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: OutlinedButton.icon(
                            onPressed: () {
                              if (paused) {
                                ctrl.resumeCapture();
                              } else {
                                ctrl.pauseCapture();
                              }
                            },
                            icon: Icon(
                              paused ? Icons.play_arrow : Icons.pause,
                              size: 18,
                            ),
                            label: Text(paused ? 'Resume' : 'Pause'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: FilledButton.icon(
                            onPressed: ctrl.stopCapture,
                            icon: const Icon(Icons.stop, size: 18),
                            label: const Text('Stop'),
                            style: FilledButton.styleFrom(
                              backgroundColor: context.vani.statusCritical,
                              foregroundColor: Theme.of(
                                context,
                              ).colorScheme.onError,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _LiveMonitor(ctrl: ctrl, paused: paused),
                  if (showInlineTranscript &&
                      ctrl.transcribeWhileRecording.value &&
                      ctrl.modelLoaded.value) ...[
                    const SizedBox(height: 12),
                    Watch((context) {
                      final compact = MediaQuery.sizeOf(context).width < 600;
                      return TranscriptView(
                        segments: ctrl.transcriptSegments.value,
                        partial: ctrl.partialSegment.value,
                        totalInferenceMs: ctrl.totalInferenceMs.value,
                        compact: compact,
                      );
                    }),
                  ],
                  if (filePath != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: context.vani.chartSurface,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.save_alt,
                            size: 14,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              fileName(filePath),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              );
            }),
          ],
        ),
      ),
    );
  }
}

/// Model summary + quick model picker trigger + live transcription toggle.
class _ModelPanel extends StatelessWidget {
  const _ModelPanel({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    return Watch((context) {
      final ready = ctrl.modelLoaded.value;
      final downloading = ctrl.modelDownloadProgress.value;
      final capturing = ctrl.isCapturing.value;
      final switching = ctrl.switchingModelLabel.value;
      final busy = capturing || ctrl.isLoading.value || switching != null;
      final engine = ctrl.activeEngine.value;
      return Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 8, 10),
        decoration: BoxDecoration(
          color: tokens.chartSurface.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.65),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (switching != null)
                  SizedBox(
                    width: 34,
                    height: 34,
                    child: Padding(
                      padding: const EdgeInsets.all(7),
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: scheme.primary,
                      ),
                    ),
                  )
                else
                  IconTile(
                    icon: ready ? Icons.auto_awesome : Icons.hourglass_top,
                    color: ready ? scheme.primary : tokens.statusWarning,
                    size: 34,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'TRANSCRIPTION MODEL',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.9,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        switching != null
                            ? 'Switching to $switching…'
                            : ready
                            ? ctrl.modelKind.value
                            : 'Loading model…',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          height: 1.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (switching == null && ready && engine.isNotEmpty)
                        Text(
                          'Engine · $engine',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: busy ? null : () => showModelPicker(context, ctrl),
                  icon: const Icon(Icons.tune, size: 15),
                  label: const Text('Models', style: TextStyle(fontSize: 12)),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              ],
            ),
            if (downloading != null)
              Padding(
                padding: const EdgeInsets.only(top: 10, right: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: downloading,
                          minHeight: 5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${(downloading * 100).round()}%',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 6),
            Divider(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.55),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.closed_caption_outlined,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Live transcription',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'Transcribe while recording',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 44,
                  height: 30,
                  child: FittedBox(
                    fit: BoxFit.contain,
                    child: Switch(
                      value: ctrl.transcribeWhileRecording.value,
                      onChanged: (capturing || !ready)
                          ? null
                          : (v) => ctrl.transcribeWhileRecording.value = v,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    });
  }
}

/// Instrument-style live signal panel used during capture.
class _LiveMonitor extends StatelessWidget {
  const _LiveMonitor({required this.ctrl, required this.paused});

  final VaniController ctrl;
  final bool paused;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    return Watch((context) {
      final elapsed = ctrl.recordingSeconds.value;
      final speechSecs = ctrl.speechSeconds.value;
      final silenceSecs = (elapsed - speechSecs).clamp(0.0, elapsed);
      final speechPct = elapsed > 0.5
          ? (speechSecs / elapsed * 100).round()
          : null;
      final speech = ctrl.isSpeechActive.value;

      String clock(double secs) {
        final m = secs ~/ 60;
        final s = (secs % 60).toStringAsFixed(1).padLeft(4, '0');
        return '$m:$s';
      }

      final (statusText, statusColor) = paused
          ? ('Paused', tokens.statusWarning)
          : speech
          ? ('Voice detected', tokens.statusGood)
          : ('Listening', tokens.silence);

      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: tokens.chartSurface.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.monitor_heart_outlined,
                  size: 14,
                  color: scheme.primary,
                ),
                const SizedBox(width: 6),
                Text(
                  'LIVE MONITORS',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: statusColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _MonitorLabel(label: 'OSCILLOSCOPE', color: tokens.dataSecondary),
            const SizedBox(height: 5),
            ScopeView(
              samples: ctrl.scopeSamples.value,
              height: 66,
              framed: false,
            ),
            const SizedBox(height: 10),
            _MonitorLabel(label: 'SPECTRUM', color: tokens.dataPrimary),
            const SizedBox(height: 5),
            SpectrumView(
              bins: ctrl.spectrumBins.value,
              height: 54,
              framed: false,
            ),
            const SizedBox(height: 10),
            _MonitorLabel(label: 'LEVEL HISTORY', color: tokens.dataPrimary),
            const SizedBox(height: 5),
            WaveformBarsView(
              levels: ctrl.levelHistory.value,
              speechFlags: ctrl.speechHistory.value,
              paused: paused,
              height: 48,
            ),
            const SizedBox(height: 12),
            DbMeter(
              rms: ctrl.rmsLevel.value,
              peak: ctrl.peakLevel.value,
              peakHold: ctrl.peakHold.value,
            ),
            const SizedBox(height: 12),
            SpeechRatioBar(
              speechFraction: elapsed > 0 ? speechSecs / elapsed : 0,
              speechLabel: speechPct == null
                  ? 'Speech ${clock(speechSecs)}'
                  : 'Speech ${clock(speechSecs)} ($speechPct%)',
              silenceLabel: 'Silence ${clock(silenceSecs)}',
            ),
          ],
        ),
      );
    });
  }
}

class _MonitorLabel extends StatelessWidget {
  const _MonitorLabel({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 3,
          height: 9,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(999),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.75,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
