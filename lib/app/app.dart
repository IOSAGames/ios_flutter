import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/platform_manager.dart';
import 'home_page.dart';
import 'splash_page.dart';

class MainApp extends StatefulWidget {
  const MainApp({
    super.key,
    this.platform,
    this.startHost = initializeHostBusiness,
  });

  final PlatformManager? platform;
  final Future<void> Function() startHost;

  @override
  State<MainApp> createState() => _MainAppState();
}

class _MainAppState extends State<MainApp> {
  late final PlatformManager _platform;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _platform = widget.platform ?? PlatformManager();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  Future<void> _start() async {
    await _platform.initialize();
    if (!mounted) return;
    // Start even when the native browser is covering Flutter.
    await widget.startHost();
    if (mounted) setState(() => _ready = true);
  }

  @override
  void dispose() {
    unawaited(_platform.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark(),
    home: _ready ? const HomePage() : const SplashPage(),
  );
}
