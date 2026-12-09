import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'platform_runtime.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MainApp(platform: PlatformRuntime()));
}

class MainApp extends StatelessWidget {
  const MainApp({super.key, required this.platform});

  final PlatformRuntime platform;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: Colors.black),
      home: _HomePage(platform: platform),
    );
  }
}

class _HomePage extends StatefulWidget {
  const _HomePage({required this.platform});
  final PlatformRuntime platform;

  @override
  State<_HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<_HomePage> {
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    unawaited(_initializeFacebook());
  }

  Future<void> _initializeFacebook() async {
    try {
      await widget.platform.initializeFacebook();
    } on PlatformException catch (error) {
      if (error.code != 'facebook_not_configured') {
        debugPrint('Facebook 初始化失败：${error.code}');
      }
    } catch (error) {
      debugPrint('Facebook 初始化失败：${error.runtimeType}');
    }
  }

  Future<void> _open() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      await widget.platform.openFullScreenWebView();
    } catch (error) {
      if (!mounted) return;
      final message =
          error is MissingPluginException ? '请在 iOS 设备上打开网页。' : '无法打开网页，请重试。';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: FilledButton(
            onPressed: _opening ? null : _open,
            child: const Text('打开全屏网页'),
          ),
        ),
      ),
    );
  }
}
