import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';

import '../theme.dart';
import '../vani_controller.dart';

/// Modern gradient hero: brand, a live status pill (recording / playing /
/// ready), and a theme toggle. Adapts its padding to the available width.
class HeroHeader extends StatelessWidget {
  const HeroHeader({
    super.key,
    required this.ctrl,
    required this.themeMode,
    required this.onToggleTheme,
  });

  final VaniController ctrl;
  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;

  @override
  Widget build(BuildContext context) {
    final tokens = context.vani;
    final scheme = Theme.of(context).colorScheme;
    final isCompact = MediaQuery.sizeOf(context).width < 480;

    final (themeIcon, themeLabel) = switch (themeMode) {
      ThemeMode.system => (Icons.brightness_auto, 'Auto'),
      ThemeMode.light => (Icons.light_mode, 'Light'),
      ThemeMode.dark => (Icons.dark_mode, 'Dark'),
    };

    return Container(
      padding: EdgeInsets.all(isCompact ? 18 : 22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tokens.dataPrimary,
            Color.lerp(tokens.dataPrimary, tokens.dataSecondary, 0.6)!,
          ],
        ),
        boxShadow: [
          BoxShadow(
            color: tokens.dataPrimary.withValues(alpha: 0.25),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.graphic_eq,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'NitroVani',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                      ),
                    ),
                    Text(
                      'Cross-platform audio · Nitro FFI',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.8),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              _GlassButton(
                icon: themeIcon,
                label: isCompact ? null : themeLabel,
                onTap: onToggleTheme,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Watch((context) {
            final recording = ctrl.isCapturing.value;
            final paused = ctrl.isCapturePaused.value;
            final replaying = ctrl.isReplaying.value;
            final (icon, label, tint) = recording
                ? (
                    paused ? Icons.pause_circle : Icons.fiber_manual_record,
                    paused ? 'Paused' : 'Recording',
                    paused ? tokens.statusWarning : scheme.error,
                  )
                : replaying
                ? (Icons.play_circle, 'Playing', tokens.statusGood)
                : (Icons.check_circle, 'Ready', tokens.statusGood);
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _StatusPill(icon: icon, label: label, tint: tint),
                Watch(
                  (context) => _StatusPill(
                    icon: Icons.memory,
                    label: ctrl.modelLoaded.value
                        ? 'Model ready'
                        : 'Loading model',
                    tint: ctrl.modelLoaded.value
                        ? tokens.statusGood
                        : tokens.statusWarning,
                  ),
                ),
                Watch(
                  (context) => _StatusPill(
                    icon: Icons.library_music_outlined,
                    label: '${ctrl.recordings.value.length} recordings',
                    tint: Colors.white,
                  ),
                ),
              ],
            );
          }),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.icon,
    required this.label,
    required this.tint,
  });

  final IconData icon;
  final String label;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 14,
            color: tint == Colors.white ? Colors.white : tint,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassButton extends StatelessWidget {
  const _GlassButton({required this.icon, this.label, required this.onTap});

  final IconData icon;
  final String? label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.18),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: label == null ? 10 : 12,
            vertical: 10,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: Colors.white, size: 18),
              if (label != null) ...[
                const SizedBox(width: 6),
                Text(
                  label!,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
