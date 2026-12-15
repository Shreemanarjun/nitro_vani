import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:nitro/nitro.dart' hide Size;
import 'package:signals_flutter/signals_flutter.dart';

import 'theme.dart';
import 'vani_controller.dart';
import 'widgets/common.dart';
import 'widgets/model_picker.dart';
import 'widgets/permission_card.dart';
import 'widgets/player_card.dart';
import 'widgets/recorder_card.dart';
import 'widgets/transcript_view.dart';

SemanticsHandle? _semanticsHandle;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Keep the Flutter semantics tree available to desktop accessibility
  // clients (VoiceOver, UI automation) for the lifetime of the app.
  _semanticsHandle ??= SemanticsBinding.instance.ensureSemantics();
  SignalsObserver.instance = null;
  NitroConfig.instance
    ..debugMode = true
    ..enable(level: NitroLogLevel.verbose);
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final _themeMode = ValueNotifier<ThemeMode>(ThemeMode.system);

  @override
  void dispose() {
    _themeMode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: _themeMode,
      builder: (context, mode, _) => MaterialApp(
        title: 'NitroVani Studio',
        debugShowCheckedModeBanner: false,
        theme: buildVaniLightTheme(),
        darkTheme: buildVaniDarkTheme(),
        themeMode: mode,
        home: DemoPage(themeMode: _themeMode),
      ),
    );
  }
}

class DemoPage extends StatefulWidget {
  const DemoPage({super.key, required this.themeMode});

  final ValueNotifier<ThemeMode> themeMode;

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

  void _cycleTheme() {
    final next = switch (widget.themeMode.value) {
      ThemeMode.system => ThemeMode.light,
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
    };
    widget.themeMode.value = next;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tokens = context.vani;
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  scheme.surface,
                  Color.lerp(
                    scheme.surface,
                    tokens.dataPrimary,
                    isDark ? 0.08 : 0.035,
                  )!,
                  scheme.surface,
                ],
                stops: const [0, 0.48, 1],
              ),
            ),
          ),
          Positioned(
            top: -180,
            right: -120,
            child: IgnorePointer(
              child: Container(
                width: 440,
                height: 440,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      tokens.dataPrimary.withValues(
                        alpha: isDark ? 0.18 : 0.09,
                      ),
                      tokens.dataPrimary.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: -220,
            left: -160,
            child: IgnorePointer(
              child: Container(
                width: 460,
                height: 460,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      tokens.dataSecondary.withValues(
                        alpha: isDark ? 0.13 : 0.07,
                      ),
                      tokens.dataSecondary.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                _StudioHeader(
                  ctrl: _ctrl,
                  themeMode: widget.themeMode.value,
                  onToggleTheme: _cycleTheme,
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      if (constraints.maxWidth >= 1180) {
                        return _ThreeColumnLayout(ctrl: _ctrl);
                      }
                      if (constraints.maxWidth >= 760) {
                        return _TwoColumnLayout(ctrl: _ctrl);
                      }
                      return _NarrowLayout(ctrl: _ctrl);
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Top bar
// ---------------------------------------------------------------------------

class _StudioHeader extends StatelessWidget {
  const _StudioHeader({
    required this.ctrl,
    required this.themeMode,
    required this.onToggleTheme,
  });

  final VaniController ctrl;
  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final (themeIcon, themeLabel) = switch (themeMode) {
      ThemeMode.system => (Icons.brightness_auto, 'Auto'),
      ThemeMode.light => (Icons.light_mode, 'Light'),
      ThemeMode.dark => (Icons.dark_mode, 'Dark'),
    };

    return Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: isDark ? 0.72 : 0.82),
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.65),
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 640;
          return Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF4F46E5), Color(0xFF0D9488)],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: tokens.dataPrimary.withValues(alpha: 0.28),
                      blurRadius: 14,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.graphic_eq_rounded,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'NitroVani',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.6,
                        ),
                      ),
                      if (!compact) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.dataPrimary.withValues(alpha: 0.11),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: tokens.dataPrimary.withValues(alpha: 0.18),
                            ),
                          ),
                          child: Text(
                            'STUDIO',
                            style: TextStyle(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1,
                              color: tokens.dataPrimary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (!compact)
                    Text(
                      'On-device speech workspace',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 20),
              if (!compact)
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _ModelQuickChip(ctrl: ctrl),
                  ),
                )
              else
                const Spacer(),
              const SizedBox(width: 10),
              _HeaderStatusChip(ctrl: ctrl),
              const SizedBox(width: 10),
              Tooltip(
                message: 'Theme: $themeLabel',
                child: IconButton.filledTonal(
                  onPressed: onToggleTheme,
                  icon: Icon(themeIcon, size: 20),
                  style: IconButton.styleFrom(fixedSize: const Size(42, 42)),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ModelQuickChip extends StatelessWidget {
  const _ModelQuickChip({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    return Watch((context) {
      final loaded = ctrl.modelLoaded.value;
      final kind = ctrl.modelKind.value;
      final engine = ctrl.activeEngine.value;
      final switching = ctrl.switchingModelLabel.value;
      final busy =
          ctrl.isCapturing.value || ctrl.isLoading.value || switching != null;
      return Tooltip(
        message: switching != null
            ? 'Switching model…'
            : busy
            ? 'Finish the current recording or operation before changing models'
            : 'Open model library',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: busy ? null : () => showModelPicker(context, ctrl),
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              decoration: BoxDecoration(
                color: tokens.chartSurface.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.7),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (switching != null)
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.1,
                        color: scheme.primary,
                      ),
                    )
                  else
                    Icon(
                      loaded ? Icons.auto_awesome : Icons.hourglass_top,
                      size: 16,
                      color: loaded ? scheme.primary : tokens.statusWarning,
                    ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      switching != null
                          ? 'Switching to $switching…'
                          : loaded
                          ? kind
                          : 'Loading model…',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (loaded && engine.isNotEmpty) ...[
                    const SizedBox(width: 7),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        engine,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }
}

class _HeaderStatusChip extends StatelessWidget {
  const _HeaderStatusChip({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Watch((context) {
      final recording = ctrl.isCapturing.value;
      final paused = ctrl.isCapturePaused.value;
      final replaying = ctrl.isReplaying.value;
      final switching = ctrl.switchingModelLabel.value;
      final label = recording
          ? paused
                ? 'Paused'
                : 'Live'
          : replaying
          ? 'Playback'
          : switching != null
          ? 'Switching'
          : 'Ready';
      final color = recording
          ? paused
                ? context.vani.statusWarning
                : context.vani.statusCritical
          : replaying
          ? context.vani.statusGood
          : switching != null
          ? scheme.primary
          : scheme.onSurfaceVariant;
      final icon = recording
          ? (paused ? Icons.pause_circle : Icons.fiber_manual_record)
          : replaying
          ? Icons.play_circle
          : switching != null
          ? Icons.sync
          : Icons.check_circle;
      return StudioPill(icon: icon, label: label, color: color);
    });
  }
}

// ---------------------------------------------------------------------------
// Responsive layouts
// ---------------------------------------------------------------------------

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final loading = ctrl.isLoading.value;
      final switching = ctrl.switchingModelLabel.value;
      final err = ctrl.error.value;
      if (err == null && !loading && switching == null) {
        return const SizedBox.shrink();
      }
      final scheme = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (err != null) ErrorBanner(message: err),
            if (switching != null)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.22),
                  ),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        'Switching to $switching…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (loading)
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: const LinearProgressIndicator(minHeight: 4),
              ),
          ],
        ),
      );
    });
  }
}

class _ThreeColumnLayout extends StatelessWidget {
  const _ThreeColumnLayout({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _StatusBanner(ctrl: ctrl),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 380,
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      RecorderCard(ctrl: ctrl, showInlineTranscript: false),
                      const SizedBox(height: 16),
                      PermissionCard(ctrl: ctrl),
                    ],
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(child: MarkdownTranscriptWorkspace(ctrl: ctrl)),
                const SizedBox(width: 18),
                SizedBox(
                  width: 336,
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      RecordingsCard(ctrl: ctrl),
                      const SizedBox(height: 16),
                      _SessionInspector(ctrl: ctrl),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TwoColumnLayout extends StatelessWidget {
  const _TwoColumnLayout({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _StatusBanner(ctrl: ctrl),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 340,
                  child: ListView(
                    padding: const EdgeInsets.only(right: 4),
                    children: [
                      RecorderCard(ctrl: ctrl, showInlineTranscript: false),
                      const SizedBox(height: 16),
                      PermissionCard(ctrl: ctrl),
                      const SizedBox(height: 16),
                      RecordingsCard(ctrl: ctrl),
                      const SizedBox(height: 16),
                      _SessionInspector(ctrl: ctrl),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(child: MarkdownTranscriptWorkspace(ctrl: ctrl)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NarrowLayout extends StatelessWidget {
  const _NarrowLayout({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _StatusBanner(ctrl: ctrl),
              RecorderCard(ctrl: ctrl),
              const SizedBox(height: 18),
              SizedBox(
                height: 560,
                child: MarkdownTranscriptWorkspace(ctrl: ctrl),
              ),
              const SizedBox(height: 18),
              PermissionCard(ctrl: ctrl),
              const SizedBox(height: 18),
              RecordingsCard(ctrl: ctrl),
              const SizedBox(height: 18),
              _SessionInspector(ctrl: ctrl),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Session insights
// ---------------------------------------------------------------------------

class _SessionInspector extends StatelessWidget {
  const _SessionInspector({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final elapsed = ctrl.recordingSeconds.value;
      final speech = ctrl.speechSeconds.value;
      final chunks = ctrl.pcmChunksReceived.value;
      final speechPct = elapsed == 0 ? 0 : (speech / elapsed * 100).round();
      final engine = ctrl.activeEngine.value;

      return Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SectionHeader(
                icon: Icons.analytics_outlined,
                title: 'Session insights',
                subtitle: 'Live capture telemetry',
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _StatTile(
                      icon: Icons.data_usage_rounded,
                      label: 'Audio chunks',
                      value: '$chunks',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _StatTile(
                      icon: Icons.record_voice_over_outlined,
                      label: 'Speech share',
                      value: '$speechPct%',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _StatTile(
                      icon: Icons.graphic_eq_rounded,
                      label: 'Sample rate',
                      value: '${ctrl.selectedSampleRate.value} Hz',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _StatTile(
                      icon: Icons.library_music_outlined,
                      label: 'Recordings',
                      value: '${ctrl.recordings.value.length}',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _StatTile(
                icon: Icons.memory_rounded,
                label: 'Active engine',
                value: engine.isEmpty ? 'None' : engine,
              ),
            ],
          ),
        ),
      );
    });
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.vani;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: tokens.chartSurface.withValues(alpha: 0.7),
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
              Icon(icon, size: 13, color: scheme.onSurfaceVariant),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
