import 'package:flutter/material.dart';
import 'package:nitro/nitro.dart';
import 'package:signals_flutter/signals_flutter.dart';

import 'theme.dart';
import 'vani_controller.dart';
import 'widgets/common.dart';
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

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NitroVani Demo',
      debugShowCheckedModeBanner: false,
      theme: buildVaniLightTheme(),
      darkTheme: buildVaniDarkTheme(),
      themeMode: ThemeMode.system,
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
        // Constrained column keeps the cards readable on desktop windows.
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (err != null) ErrorBanner(message: err),
                if (loading) const LinearProgressIndicator(),
                const SizedBox(height: 8),
                PermissionCard(ctrl: _ctrl),
                const SizedBox(height: 16),
                RecorderCard(ctrl: _ctrl),
                const SizedBox(height: 16),
                RecordingsCard(ctrl: _ctrl),
                const SizedBox(height: 24),
              ],
            ),
          ),
        );
      }),
    );
  }
}
