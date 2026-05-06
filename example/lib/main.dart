import 'package:flutter/material.dart';
import 'package:nitro_vani/nitro_vani.dart' as plugin;
import 'package:signals_flutter/signals_flutter.dart';

import 'vani_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SignalsObserver.instance = null;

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
            _StreamStatsCard(ctrl: _ctrl),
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
                  _PermissionStatusBadge(status: ctrl.permissionStatus.value),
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
          ],
        ),
      ),
    );
  }
}

class _PermissionStatusBadge extends StatelessWidget {
  const _PermissionStatusBadge({required this.status});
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
            // Sample rate selector — only active when not capturing
            Watch((context) {
              final capturing = ctrl.isCapturing.value;
              return DropdownButtonFormField<int>(
                initialValue: ctrl.selectedSampleRate.value,
                decoration: const InputDecoration(
                  labelText: 'Sample Rate (Hz)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: _sampleRates
                    .map(
                      (r) => DropdownMenuItem(value: r, child: Text('$r Hz')),
                    )
                    .toList(),
                onChanged: capturing
                    ? null
                    : (v) {
                        if (v != null) ctrl.selectedSampleRate.value = v;
                      },
              );
            }),
            const SizedBox(height: 16),
            // Control buttons
            Watch((context) {
              final capturing = ctrl.isCapturing.value;
              final paused = ctrl.isPaused.value;

              if (!capturing) {
                return SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: ctrl.startCapture,
                    icon: const Icon(Icons.fiber_manual_record, size: 18),
                    label: const Text('Start Capture'),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.deepPurple,
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: paused
                              ? ctrl.resumeCapture
                              : ctrl.pauseCapture,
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
                    ],
                  ),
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
// Stream stats card
// ---------------------------------------------------------------------------

class _StreamStatsCard extends StatelessWidget {
  const _StreamStatsCard({required this.ctrl});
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
              'PCM Stream Stats',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Watch((context) {
              final chunks = ctrl.pcmChunksReceived.value;
              final ts = ctrl.lastChunkTimestampMs.value;
              final capturing = ctrl.isCapturing.value;

              if (!capturing && chunks == 0) {
                return const Text(
                  'Start capture to see stream data.',
                  style: TextStyle(color: Colors.grey),
                );
              }

              return Column(
                children: [
                  _StatRow(
                    label: 'Chunks received',
                    value: chunks.toString(),
                    icon: Icons.data_array,
                  ),
                  const SizedBox(height: 8),
                  _StatRow(
                    label: 'Last chunk at',
                    value: ts != null
                        ? DateTime.fromMillisecondsSinceEpoch(
                            ts,
                          ).toLocal().toIso8601String().substring(11, 23)
                        : '—',
                    icon: Icons.schedule,
                  ),
                ],
              );
            }),
          ],
        ),
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({
    required this.label,
    required this.value,
    required this.icon,
  });
  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 8),
        Text('$label: ', style: const TextStyle(fontWeight: FontWeight.w500)),
        Text(value),
      ],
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
            child: Text(
              message,
              style: const TextStyle(color: Colors.red, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
