import 'dart:io';

import 'package:flutter/material.dart';
import 'package:nitro/nitro.dart';
import 'package:nitro_vani/nitro_vani.dart' as plugin;
import 'package:signals_flutter/signals_flutter.dart';

import 'vani_controller.dart';
import 'widgets/waveform.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SignalsObserver.instance = null;
  NitroConfig.instance
    ..debugMode = true
    ..enable(level: NitroLogLevel.verbose);
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NitroVani Demo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.deepPurple),
      home: const DemoPage(),
    );
  }
}

class DemoPage extends StatefulWidget {
  const DemoPage({super.key});

  @override
  State<DemoPage> createState() => _DemoPageState();
}

class _DemoPageState extends State<DemoPage> {
  final _ctrl = VaniController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('NitroVani'), centerTitle: true),
      body: Watch((context) {
        final loading = _ctrl.isLoading.value;
        final err = _ctrl.error.value;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (err != null) _ErrorBanner(message: err),
            if (loading) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            _PermissionCard(ctrl: _ctrl),
            const SizedBox(height: 12),
            _CaptureCard(ctrl: _ctrl),
            const SizedBox(height: 12),
            _RecordingsCard(ctrl: _ctrl),
          ],
        );
      }),
    );
  }
}

// ---------------------------------------------------------------------------
// Permission card
// ---------------------------------------------------------------------------

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({required this.ctrl});
  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Microphone Permission',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Watch(
              (context) =>
                  _PermissionBadge(status: ctrl.permissionStatus.value),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: ctrl.checkPermission,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Check'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: ctrl.requestPermission,
                    icon: const Icon(Icons.mic, size: 18),
                    label: const Text('Request'),
                  ),
                ),
              ],
            ),
            // macOS help text
            const SizedBox(height: 12),
            const _MacOSPermissionHelp(),
          ],
        ),
      ),
    );
  }
}

class _PermissionBadge extends StatelessWidget {
  const _PermissionBadge({required this.status});
  final plugin.MicPermissionStatus status;

  @override
  Widget build(BuildContext context) {
    final (label, color, icon) = switch (status) {
      plugin.MicPermissionStatus.granted => (
        'Granted',
        Colors.green,
        Icons.check_circle,
      ),
      plugin.MicPermissionStatus.denied => (
        'Denied',
        Colors.orange,
        Icons.cancel,
      ),
      plugin.MicPermissionStatus.deniedForever => (
        'Permanently Denied',
        Colors.red,
        Icons.block,
      ),
      plugin.MicPermissionStatus.restricted => (
        'Restricted',
        Colors.red,
        Icons.lock,
      ),
      plugin.MicPermissionStatus.notDetermined => (
        'Not Determined',
        Colors.grey,
        Icons.help_outline,
      ),
    };
    return Row(
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w600,
            fontSize: 15,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Capture card
// ---------------------------------------------------------------------------

class _CaptureCard extends StatelessWidget {
  const _CaptureCard({required this.ctrl});
  final VaniController ctrl;

  static const _sampleRates = [8000, 16000, 44100, 48000];

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Audio Capture',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Watch((context) {
              final capturing = ctrl.isCapturing.value;
              final paused = ctrl.isCapturepaused.value;
              final saveFile = ctrl.saveToFile.value;
              final filePath = ctrl.recordingFilePath.value;
              final chunks = ctrl.pcmChunksReceived.value;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Sample rate + save-to-file row
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: ctrl.selectedSampleRate.value,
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
                        color: Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline,
                            size: 16,
                            color: Colors.grey.shade600,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Check microphone permission before recording',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade600,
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
                              backgroundColor: Colors.red,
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
                          color: paused ? Colors.orange : Colors.red,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          paused ? 'Paused' : 'Recording…',
                          style: TextStyle(
                            color: paused ? Colors.orange : Colors.red,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '$chunks chunks',
                          style: const TextStyle(
                            color: Colors.grey,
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
                      final minutes = (elapsed ~/ 60).toString();
                      final seconds =
                          (elapsed % 60).toStringAsFixed(1).padLeft(4, '0');
                      final speech = ctrl.isSpeechActive.value;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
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
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Text(
                                '⏱ $minutes:$seconds',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              const Spacer(),
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 150),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: speech
                                      ? Colors.green.withValues(alpha: 0.15)
                                      : Colors.grey.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  speech ? '● Speech' : '○ Silence',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: speech
                                        ? Colors.green.shade700
                                        : Colors.grey,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      );
                    }),
                    if (filePath != null) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(
                            Icons.save_alt,
                            size: 14,
                            color: Colors.grey,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              filePath.split('/').last,
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.grey,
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

// ---------------------------------------------------------------------------
// Recordings + replay card
// ---------------------------------------------------------------------------

class _RecordingsCard extends StatelessWidget {
  const _RecordingsCard({required this.ctrl});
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
                  Text(
                    'Recordings',
                    style: Theme.of(context).textTheme.titleMedium,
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
                    color: Colors.deepPurple.shade50,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            isPaused ? Icons.pause_circle : Icons.play_circle,
                            color: Colors.deepPurple,
                            size: 18,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              isReplaying
                                  ? replayPath.split('/').last
                                  : 'Paused',
                              style: TextStyle(
                                fontWeight: FontWeight.w500,
                                fontSize: 13,
                                color: isReplaying
                                    ? Colors.deepPurple
                                    : Colors.grey,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '$replayChunks chunks',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.grey,
                            ),
                          ),
                        ],
                      ),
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
                                color: Colors.grey.shade600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        );
                      }),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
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
                            color: Colors.red,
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
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'No recordings yet. Enable "Save file" and capture audio.',
                    style: TextStyle(color: Colors.grey),
                  ),
                )
              else
                ...files.map(
                  (file) => _RecordingTile(
                    file: file,
                    isCurrentlyReplaying:
                        replayPath == file.path && isReplaying,
                    onPlay: () => ctrl.startReplay(file.path),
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
    required this.onPlay,
    required this.onDelete,
  });

  final File file;
  final bool isCurrentlyReplaying;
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
        color: isCurrentlyReplaying ? Colors.deepPurple : null,
      ),
      title: Text(name, style: const TextStyle(fontSize: 13)),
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
              color: Colors.deepPurple,
            ),
            visualDensity: VisualDensity.compact,
            tooltip: isCurrentlyReplaying ? 'Stop' : 'Play',
            onPressed: onPlay,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.red),
            visualDensity: VisualDensity.compact,
            tooltip: 'Delete',
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Error banner
// ---------------------------------------------------------------------------

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        border: Border.all(color: Colors.red.shade200),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: Colors.red, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              message,
              style: const TextStyle(color: Colors.red, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

// Platform-specific permission help widget
class _MacOSPermissionHelp extends StatelessWidget {
  const _MacOSPermissionHelp();

  @override
  Widget build(BuildContext context) {
    final isMacOS = Theme.of(context).platform == TargetPlatform.macOS;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.blue.shade50,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: Colors.blue, size: 18),
              SizedBox(width: 8),
              Text(
                isMacOS ? 'macOS' : 'iOS',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Colors.blue[700],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            isMacOS
                ? 'If microphone access is denied, enable it in:\n'
                      'System Settings > Privacy & Security > Microphone > Enable app'
                : 'If microphone access is denied, enable it in:\n'
                      'Settings > Privacy & Security > Microphone > Enable app',
            style: TextStyle(fontSize: 12, color: Colors.blue[700]),
          ),
        ],
      ),
    );
  }
}
