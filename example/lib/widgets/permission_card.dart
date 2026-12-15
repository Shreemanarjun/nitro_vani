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
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              icon: Icons.mic_none,
              title: 'Microphone',
              subtitle: 'System capture permission',
              trailing: IconButton(
                onPressed: ctrl.checkPermission,
                icon: const Icon(Icons.refresh, size: 18),
                visualDensity: VisualDensity.compact,
                tooltip: 'Re-check permission',
              ),
            ),
            const SizedBox(height: 14),
            Watch((context) {
              final status = ctrl.permissionStatus.value;
              final granted = status == plugin.MicPermissionStatus.granted;
              final blocked =
                  status == plugin.MicPermissionStatus.deniedForever ||
                  status == plugin.MicPermissionStatus.restricted ||
                  status == plugin.MicPermissionStatus.denied;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PermissionBadge(status: status),
                  if (!granted) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: ctrl.checkPermission,
                            icon: const Icon(Icons.refresh, size: 17),
                            label: const Text('Check'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: ctrl.requestPermission,
                            icon: const Icon(Icons.mic, size: 17),
                            label: const Text('Request'),
                          ),
                        ),
                      ],
                    ),
                    if (blocked) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: ctrl.openSettings,
                          icon: const Icon(Icons.settings, size: 17),
                          label: const Text('Open Settings'),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    const _PermissionHelp(),
                  ] else ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(
                          Icons.verified_user_outlined,
                          size: 15,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            'The app can capture from the selected input.',
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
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
    return StudioPill(icon: icon, label: label, color: color);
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
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: scheme.primary, size: 16),
              const SizedBox(width: 7),
              Text(
                title,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            'If microphone access is denied, enable it in:\n$path',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.35,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
