import 'package:flutter/material.dart';
import 'package:nitro_vani/nitro_vani.dart' as plugin;
import 'package:signals_flutter/signals_flutter.dart';

import '../theme.dart';
import '../vani_controller.dart';
import 'common.dart';

// ---------------------------------------------------------------------------
// Permission card
// ---------------------------------------------------------------------------

class PermissionCard extends StatelessWidget {
  const PermissionCard({super.key, required this.ctrl});
  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(icon: Icons.mic_none, title: 'Microphone Permission'),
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
            Watch((context) {
              final status = ctrl.permissionStatus.value;
              final blocked =
                  status == plugin.MicPermissionStatus.deniedForever ||
                  status == plugin.MicPermissionStatus.restricted ||
                  status == plugin.MicPermissionStatus.denied;
              if (!blocked) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: ctrl.openSettings,
                    icon: const Icon(Icons.settings, size: 18),
                    label: const Text('Open Settings'),
                  ),
                ),
              );
            }),
            // macOS help text
            const SizedBox(height: 12),
            const _PermissionHelp(),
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
    final tokens = context.vani;
    final (label, color, icon) = switch (status) {
      plugin.MicPermissionStatus.granted => (
        'Granted',
        tokens.statusGood,
        Icons.check_circle,
      ),
      plugin.MicPermissionStatus.denied => (
        'Denied',
        tokens.statusWarning,
        Icons.cancel,
      ),
      plugin.MicPermissionStatus.deniedForever => (
        'Permanently Denied',
        tokens.statusCritical,
        Icons.block,
      ),
      plugin.MicPermissionStatus.restricted => (
        'Restricted',
        tokens.statusCritical,
        Icons.lock,
      ),
      plugin.MicPermissionStatus.notDetermined => (
        'Not Determined',
        tokens.silence,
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

/// Where to re-enable a denied microphone on the running platform.
class _PermissionHelp extends StatelessWidget {
  const _PermissionHelp();

  static const _help = {
    TargetPlatform.macOS: (
      'macOS',
      'System Settings > Privacy & Security > Microphone > enable the app',
    ),
    TargetPlatform.iOS: (
      'iOS',
      'Settings > Privacy & Security > Microphone > enable the app',
    ),
    TargetPlatform.android: (
      'Android',
      'Settings > Apps > this app > Permissions > Microphone > Allow',
    ),
    TargetPlatform.windows: (
      'Windows',
      'Settings > Privacy & security > Microphone > allow desktop apps',
    ),
    TargetPlatform.linux: (
      'Linux',
      'Check the input device in your sound settings (PulseAudio/PipeWire); '
          'sandboxed apps also need the audio portal permission',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final (title, path) =
        _help[Theme.of(context).platform] ?? _help[TargetPlatform.linux]!;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.vani.chartSurface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: scheme.primary, size: 18),
              const SizedBox(width: 8),
              Text(
                title,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            'If microphone access is denied, enable it in:\n$path',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
