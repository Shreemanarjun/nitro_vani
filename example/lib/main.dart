import 'package:flutter/material.dart';
import 'package:nitro/nitro.dart';
import 'package:signals_flutter/signals_flutter.dart';

import 'theme.dart';
import 'vani_controller.dart';
import 'widgets/common.dart';
import 'widgets/hero_header.dart';
import 'widgets/permission_card.dart';
import 'widgets/player_card.dart';
import 'widgets/recorder_card.dart';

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
        title: 'NitroVani',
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
      body: SafeArea(
        child: Watch((context) {
          final loading = _ctrl.isLoading.value;
          final err = _ctrl.error.value;
          final width = MediaQuery.sizeOf(context).width;
          final isWide = width >= 900;

          final header = HeroHeader(
            ctrl: _ctrl,
            themeMode: widget.themeMode.value,
            onToggleTheme: _cycleTheme,
          );
          final banner = Column(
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

          return isWide
              ? _WideLayout(ctrl: _ctrl, header: header, banner: banner)
              : _NarrowLayout(ctrl: _ctrl, header: header, banner: banner);
        }),
      ),
    );
  }
}

/// Phone / narrow window: one scrolling column.
class _NarrowLayout extends StatelessWidget {
  const _NarrowLayout({
    required this.ctrl,
    required this.header,
    required this.banner,
  });

  final VaniController ctrl;
  final Widget header;
  final Widget banner;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            header,
            const SizedBox(height: 16),
            banner,
            PermissionCard(ctrl: ctrl),
            const SizedBox(height: 16),
            RecorderCard(ctrl: ctrl),
            const SizedBox(height: 16),
            RecordingsCard(ctrl: ctrl),
          ],
        ),
      ),
    );
  }
}

/// Tablet / desktop: header on top, then two independently scrolling columns —
/// capture on the left, library/player on the right.
class _WideLayout extends StatelessWidget {
  const _WideLayout({
    required this.ctrl,
    required this.header,
    required this.banner,
  });

  final VaniController ctrl;
  final Widget header;
  final Widget banner;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1180),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              const SizedBox(height: 12),
              banner,
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.only(right: 12, bottom: 24),
                        children: [
                          PermissionCard(ctrl: ctrl),
                          const SizedBox(height: 16),
                          RecorderCard(ctrl: ctrl),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.only(left: 12, bottom: 24),
                        children: [
                          RecordingsCard(ctrl: ctrl),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
