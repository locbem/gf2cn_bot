import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'state/app_controller.dart';
import 'ui/screens/home_shell.dart';
import 'ui/screens/setup_page.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(); // trình phát video native (PV)
  // Bộ đệm ảnh trong RAM rộng hơn mặc định để cuộn qua lại mượt hơn.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 200 << 20;
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: AppColors.surface,
    systemNavigationBarIconBrightness: Brightness.light,
  ));

  final controller = AppController();
  try {
    await controller.init();
    runApp(Gf2WikiApp(controller: controller));
  } catch (e) {
    // Init lỗi (prefs/thư mục/cache hỏng) thì hiện màn hình lỗi + thử lại,
    // không để app chết ở màn hình đen.
    runApp(_InitErrorApp(error: e));
  }
}

class _InitErrorApp extends StatefulWidget {
  const _InitErrorApp({required this.error});

  final Object error;

  @override
  State<_InitErrorApp> createState() => _InitErrorAppState();
}

class _InitErrorAppState extends State<_InitErrorApp> {
  late Object _error = widget.error;
  bool _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    final controller = AppController();
    try {
      await controller.init();
      runApp(Gf2WikiApp(controller: controller));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _retrying = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: Gf2WikiApp._theme,
      darkTheme: Gf2WikiApp._theme,
      themeMode: ThemeMode.dark,
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline_rounded, size: 48, color: Colors.redAccent),
                  const SizedBox(height: 16),
                  const Text(
                    'Không khởi động được app',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '$_error',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.textDim),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: _retrying ? null : _retry,
                    icon: _retrying
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : const Icon(Icons.refresh_rounded),
                    label: const Text('Thử lại'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class Gf2WikiApp extends StatelessWidget {
  const Gf2WikiApp({super.key, required this.controller});

  final AppController controller;

  // Tạo theme một lần (tránh rebuild/animate theme mỗi khi trạng thái đổi).
  static final ThemeData _theme = buildAppTheme();

  @override
  Widget build(BuildContext context) {
    return AppScope(
      controller: controller,
      child: MaterialApp(
        onGenerateTitle: (context) => AppScope.of(context).s.t('app_title'),
        debugShowCheckedModeBanner: false,
        theme: _theme,
        darkTheme: _theme,
        themeMode: ThemeMode.dark,
        scrollBehavior: const AppScrollBehavior(),
        home: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => AnimatedSwitcher(
            duration: const Duration(milliseconds: 350),
            child: controller.setupDone
                ? const HomeShell(key: ValueKey('home'))
                : const SetupPage(key: ValueKey('setup')),
          ),
        ),
      ),
    );
  }
}
