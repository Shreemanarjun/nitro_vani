import 'package:flutter/material.dart';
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
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(icon: Icons.graphic_eq, title: 'Recorder'),
            const SizedBox(height: 8),
            // Transcription toggle + model status.
            Watch((context) {
              final ready = ctrl.modelLoaded.value;
              final downloading = ctrl.modelDownloadProgress.value;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        ready ? Icons.check_circle : Icons.hourglass_empty,
                        size: 15,
                        color: ready
                            ? context.vani.statusGood
                            : Theme.of(context).hintColor,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          ready
                              ? 'Model: ${ctrl.modelKind.value}'
                              : 'Loading transcription model…',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).hintColor,
                          ),
                        ),
                      ),
                      const Text('Transcribe', style: TextStyle(fontSize: 12)),
                      Switch(
                        value: ctrl.transcribeWhileRecording.value,
                        onChanged: (ctrl.isCapturing.value || !ready)
                            ? null
                            : (v) => ctrl.transcribeWhileRecording.value = v,
                      ),
                    ],
                  ),
                  if (downloading != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: LinearProgressIndicator(value: downloading),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${(downloading * 100).round()}%',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    )
                  else
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: ctrl.isCapturing.value
                            ? null
                            : () => showModelPicker(context, ctrl),
                        icon: const Icon(Icons.tune, size: 16),
                        label: const Text('Switch / add model'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                        ),
                      ),
                    ),
                ],
              );
            }),
            const SizedBox(height: 8),
            Watch((context) {
              final capturing = ctrl.isCapturing.value;
              final paused = ctrl.isCapturePaused.value;
              final saveFile = ctrl.saveToFile.value;
              final filePath = ctrl.recordingFilePath.value;
              final chunks = ctrl.pcmChunksReceived.value;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Input-device picker (from VaniAudio.getInputDevices).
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
                  // Sample rate + save-to-file row
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: ctrl.selectedSampleRate.value,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Sample Rate',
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
                      const SizedBox(width: 12),
                      Column(
                        children: [
                          const Text(
                            'Save file',
                            style: TextStyle(fontSize: 12),
                          ),
                          Switch(
                            value: saveFile,
                            onChanged: capturing
                                ? null
                                : (v) => ctrl.saveToFile.value = v,
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Status info and debug help
                  if (!capturing) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: context.vani.chartSurface,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline,
                            size: 16,
                            color: Theme.of(context).hintColor,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Check microphone permission before recording',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Controls
                  if (!capturing)
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: ctrl.startCapture,
                        icon: const Icon(Icons.fiber_manual_record, size: 18),
                        label: const Text('Start Capture'),
                      ),
                    )
                  else ...[
                    Row(
                      children: [
                        Expanded(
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
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: ctrl.stopCapture,
                            icon: const Icon(Icons.stop, size: 18),
                            label: const Text('Stop'),
                            style: FilledButton.styleFrom(
                              backgroundColor: context.vani.statusCritical,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    // Status row
                    Row(
                      children: [
                        Icon(
                          paused ? Icons.pause_circle : Icons.circle,
                          size: 12,
                          color: paused
                              ? context.vani.statusWarning
                              : context.vani.statusCritical,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          paused ? 'Paused' : 'Recording…',
                          style: TextStyle(
                            color: paused
                                ? context.vani.statusWarning
                                : context.vani.statusCritical,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '$chunks chunks',
                          style: TextStyle(
                            color: Theme.of(context).hintColor,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // Live visuals — all levels come from the shared C++
                    // processor (computeLevels); the scope shows raw PCM.
                    Watch((context) {
                      final elapsed = ctrl.recordingSeconds.value;
                      final speechSecs = ctrl.speechSeconds.value;
                      final silenceSecs = (elapsed - speechSecs).clamp(
                        0.0,
                        elapsed,
                      );
                      final speechPct = elapsed > 0.5
                          ? (speechSecs / elapsed * 100).round()
                          : null;
                      final speech = ctrl.isSpeechActive.value;

                      String clock(double secs) {
                        final m = secs ~/ 60;
                        final s = (secs % 60)
                            .toStringAsFixed(1)
                            .padLeft(4, '0');
                        return '$m:$s';
                      }

                      final tokens = context.vani;
                      final (statusText, statusColor) = paused
                          ? ('Paused', tokens.statusWarning)
                          : speech
                          ? ('Recording — Voice detected', tokens.statusGood)
                          : ('Recording — Silence', tokens.silence);

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Big elapsed-time clock, like a real recorder.
                          Center(
                            child: Text(
                              clock(elapsed),
                              style: const TextStyle(
                                fontSize: 36,
                                fontWeight: FontWeight.w300,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          Center(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 150),
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: statusColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  statusText,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: statusColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          ScopeView(samples: ctrl.scopeSamples.value),
                          const SizedBox(height: 8),
                          SpectrumView(bins: ctrl.spectrumBins.value),
                          const SizedBox(height: 8),
                          // Bars tinted by the energy VAD: grey = silence.
                          WaveformBarsView(
                            levels: ctrl.levelHistory.value,
                            speechFlags: ctrl.speechHistory.value,
                            paused: paused,
                          ),
                          const SizedBox(height: 8),
                          DbMeter(
                            rms: ctrl.rmsLevel.value,
                            peak: ctrl.peakLevel.value,
                            peakHold: ctrl.peakHold.value,
                          ),
                          const SizedBox(height: 10),
                          SpeechRatioBar(
                            speechFraction: elapsed > 0
                                ? speechSecs / elapsed
                                : 0,
                            speechLabel: speechPct == null
                                ? 'Speech ${clock(speechSecs)}'
                                : 'Speech ${clock(speechSecs)} ($speechPct%)',
                            silenceLabel: 'Silence ${clock(silenceSecs)}',
                          ),
                          // Live transcription over the capture stream — one
                          // card per recognized utterance, each showing its
                          // audio time-range, confidence and transcribe latency.
                          if (showInlineTranscript &&
                              ctrl.transcribeWhileRecording.value &&
                              ctrl.modelLoaded.value) ...[
                            const SizedBox(height: 10),
                            Watch((context) {
                              final compact =
                                  MediaQuery.sizeOf(context).width < 600;
                              return TranscriptView(
                                segments: ctrl.transcriptSegments.value,
                                partial: ctrl.partialSegment.value,
                                totalInferenceMs: ctrl.totalInferenceMs.value,
                                compact: compact,
                              );
                            }),
                          ],
                        ],
                      );
                    }),
                    if (filePath != null) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(
                            Icons.save_alt,
                            size: 14,
                            color: Theme.of(context).hintColor,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              fileName(filePath),
                              style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).hintColor,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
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
