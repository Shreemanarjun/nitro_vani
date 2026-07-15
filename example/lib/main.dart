import 'package:flutter/material.dart';
import 'package:nitro/nitro.dart';
import 'package:signals_flutter/signals_flutter.dart';

import 'theme.dart';
import 'vani_controller.dart';
import 'widgets/common.dart';
import 'widgets/permission_card.dart';
import 'widgets/player_card.dart';
import 'widgets/recorder_card.dart';
import 'widgets/transcript_view.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
    return Scaffold(
      // LayoutBuilder drives responsiveness off the ACTUAL available width, so
      // panels size to the space they really get. The desktop shell itself
      // adapts its column count internally (see _DesktopLayout).
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 900;
            return wide
                ? _DesktopLayout(
                    ctrl: _ctrl,
                    themeMode: widget.themeMode.value,
                    onToggleTheme: _cycleTheme,
                  )
                : _NarrowLayout(
                    ctrl: _ctrl,
                    themeMode: widget.themeMode.value,
                    onToggleTheme: _cycleTheme,
                  );
          },
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final loading = ctrl.isLoading.value;
      final err = ctrl.error.value;
      if (err == null && !loading) return const SizedBox.shrink();
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (err != null) ErrorBanner(message: err),
          if (loading)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: LinearProgressIndicator(),
            ),
        ],
      );
    });
  }
}

class _NarrowLayout extends StatelessWidget {
  const _NarrowLayout({
    required this.ctrl,
    required this.themeMode,
    required this.onToggleTheme,
  });

  final VaniController ctrl;
  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            _TopBar(
              ctrl: ctrl,
              themeMode: themeMode,
              onToggleTheme: onToggleTheme,
            ),
            _StatusBanner(ctrl: ctrl),
            PermissionCard(ctrl: ctrl),
            const SizedBox(height: 16),
            RecorderCard(ctrl: ctrl),
            const SizedBox(height: 16),
            SizedBox(
              height: 520,
              child: MarkdownTranscriptWorkspace(ctrl: ctrl),
            ),
            const SizedBox(height: 16),
            RecordingsCard(ctrl: ctrl),
          ],
        ),
      ),
    );
  }
}

class _DesktopLayout extends StatelessWidget {
  const _DesktopLayout({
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
    return Row(
      children: [
        _Sidebar(ctrl: ctrl),
        Expanded(
          child: Column(
            children: [
              _TopBar(
                ctrl: ctrl,
                themeMode: themeMode,
                onToggleTheme: onToggleTheme,
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: Column(
                    children: [
                      _StatusBanner(ctrl: ctrl),
                      Expanded(
                        // Adapt the pane count to the width actually available
                        // for the content row: a third (recordings) rail only
                        // when the middle transcript would still be roomy.
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final threeColumn = constraints.maxWidth >= 1000;
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  width: 340,
                                  child: ListView(
                                    padding: const EdgeInsets.only(right: 12),
                                    children: [
                                      RecorderCard(
                                        ctrl: ctrl,
                                        showInlineTranscript: false,
                                      ),
                                      const SizedBox(height: 16),
                                      PermissionCard(ctrl: ctrl),
                                      // Fold the recordings rail in here when
                                      // there isn't room for a third column.
                                      if (!threeColumn) ...[
                                        const SizedBox(height: 16),
                                        RecordingsCard(ctrl: ctrl),
                                        const SizedBox(height: 16),
                                        _SessionInspector(ctrl: ctrl),
                                      ],
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 4),
                                    child:
                                        MarkdownTranscriptWorkspace(ctrl: ctrl),
                                  ),
                                ),
                                if (threeColumn)
                                  SizedBox(
                                    width: 320,
                                    child: ListView(
                                      padding: const EdgeInsets.only(left: 12),
                                      children: [
                                        RecordingsCard(ctrl: ctrl),
                                        const SizedBox(height: 16),
                                        _SessionInspector(ctrl: ctrl),
                                      ],
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Container(width: 1, color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ],
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 72,
      color: scheme.surfaceContainerLow,
      child: Column(
        children: [
          const SizedBox(height: 18),
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.graphic_eq, color: scheme.onPrimary),
          ),
          const SizedBox(height: 24),
          const _RailIcon(
            icon: Icons.mic_none,
            selected: true,
            tooltip: 'Capture',
          ),
          const _RailIcon(
            icon: Icons.article_outlined,
            selected: false,
            tooltip: 'Transcript',
          ),
          const _RailIcon(
            icon: Icons.library_music_outlined,
            selected: false,
            tooltip: 'Recordings',
          ),
          const Spacer(),
          Watch((context) {
            final active = ctrl.isCapturing.value;
            return Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: active
                      ? context.vani.statusCritical
                      : scheme.outlineVariant,
                  shape: BoxShape.circle,
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}

class _RailIcon extends StatelessWidget {
  const _RailIcon({
    required this.icon,
    required this.selected,
    required this.tooltip,
  });

  final IconData icon;
  final bool selected;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Container(
        width: 44,
        height: 44,
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: selected ? scheme.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(
          icon,
          color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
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
    final (themeIcon, themeLabel) = switch (themeMode) {
      ThemeMode.system => (Icons.brightness_auto, 'Auto'),
      ThemeMode.light => (Icons.light_mode, 'Light'),
      ThemeMode.dark => (Icons.dark_mode, 'Dark'),
    };

    return Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          Expanded(
            child: Watch((context) {
              final recording = ctrl.isCapturing.value;
              final paused = ctrl.isCapturepaused.value;
              final title = recording
                  ? paused
                      ? 'Recording paused'
                      : 'Recording session'
                  : 'NitroVani Studio';
              final subtitle = ctrl.modelLoaded.value
                  ? '${ctrl.modelKind.value} ready'
                  : 'Transcription model loading';
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                ],
              );
            }),
          ),
          _TopBarChip(ctrl: ctrl),
          const SizedBox(width: 10),
          Tooltip(
            message: 'Theme: $themeLabel',
            child: IconButton.filledTonal(
              onPressed: onToggleTheme,
              icon: Icon(themeIcon),
            ),
          ),
        ],
      ),
    );
  }
}

class _TopBarChip extends StatelessWidget {
  const _TopBarChip({required this.ctrl});

  final VaniController ctrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Watch((context) {
      final recording = ctrl.isCapturing.value;
      final replaying = ctrl.isReplaying.value;
      final label = recording
          ? 'Live'
          : replaying
              ? 'Playback'
              : 'Ready';
      final color = recording
          ? context.vani.statusCritical
          : replaying
              ? context.vani.statusGood
              : scheme.onSurfaceVariant;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Icon(Icons.circle, size: 9, color: color),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(color: color, fontWeight: FontWeight.w800),
            ),
          ],
        ),
      );
    });
  }
}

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

      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionHeader(
                icon: Icons.analytics_outlined,
                title: 'Session Inspector',
              ),
              const SizedBox(height: 14),
              _InspectorRow(label: 'Audio chunks', value: '$chunks'),
              _InspectorRow(label: 'Speech share', value: '$speechPct%'),
              _InspectorRow(
                label: 'Sample rate',
                value: '${ctrl.selectedSampleRate.value} Hz',
              ),
              _InspectorRow(
                label: 'Recordings',
                value: '${ctrl.recordings.value.length}',
              ),
            ],
          ),
        ),
      );
    });
  }
}

class _InspectorRow extends StatelessWidget {
  const _InspectorRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 13,
              ),
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
