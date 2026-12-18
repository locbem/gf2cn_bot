import 'package:flutter/material.dart';

import '../../state/app_controller.dart';
import '../../state/app_update.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'section_page.dart';
import 'settings_page.dart';

/// Khung chính: thanh điều hướng dưới (điện thoại) hoặc bên trái (Windows/màn rộng).
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final Set<int> _visited = {0};

  static const _sections = ['handbook', 'world', 'news'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final app = AppScope.read(context);
      _checkAppUpdate();
      app.startBackgroundTasks(onTranslationUpdated: () {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppScope.read(context).s.t('translation_updated_snack'))),
        );
      });
    });
  }

  // Mở app là kiểm tra bản mới một lần, có thì hỏi ngay.
  static bool _updateChecked = false;

  Future<void> _checkAppUpdate() async {
    if (_updateChecked) return;
    _updateChecked = true;
    String? v;
    try {
      v = await AppUpdate.check();
    } catch (_) {
      return; // lỗi mạng thì im lặng, vào Cài đặt kiểm tra tay vẫn được
    }
    if (v == null || !mounted) return;
    final s = AppScope.read(context).s;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(s.t('update_dialog')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.t('no')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.t('yes')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await AppUpdate.downloadAndInstall();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  void _select(int i) {
    if (i == _index) return;
    setState(() {
      _index = i;
      _visited.add(i);
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.s;
    final destinations = <(IconData, IconData, String)>[
      (Icons.menu_book_outlined, Icons.menu_book_rounded, s.t('nav_handbook')),
      (Icons.public_outlined, Icons.public_rounded, s.t('nav_world')),
      (Icons.perm_media_outlined, Icons.perm_media_rounded, s.t('nav_news')),
      (Icons.settings_outlined, Icons.settings_rounded, s.t('settings')),
    ];

    final pages = [
      for (final key in _sections) SectionPage(sectionKey: key),
      const SettingsPage(),
    ];

    // Chỉ dựng trang khi đã từng mở (khởi động nhanh hơn), sau đó giữ trạng thái.
    final body = IndexedStack(
      index: _index,
      children: [
        for (var i = 0; i < pages.length; i++)
          _visited.contains(i) ? pages[i] : const SizedBox.shrink(),
      ],
    );

    final wide = MediaQuery.sizeOf(context).width >= kWideBreakpoint;

    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _select(0);
      },
      child: wide
          ? Scaffold(
              body: Row(
                children: [
                  NavigationRail(
                    selectedIndex: _index,
                    onDestinationSelected: _select,
                    extended: MediaQuery.sizeOf(context).width >= 1280,
                    minExtendedWidth: 200,
                    labelType: MediaQuery.sizeOf(context).width >= 1280
                        ? NavigationRailLabelType.none
                        : NavigationRailLabelType.all,
                    leading: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: _RailLogo(),
                    ),
                    destinations: [
                      for (final d in destinations)
                        NavigationRailDestination(
                          icon: Icon(d.$1),
                          selectedIcon: Icon(d.$2),
                          label: Text(d.$3),
                        ),
                    ],
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: Column(
                      children: [
                        const _DownloadStrip(),
                        Expanded(child: body),
                      ],
                    ),
                  ),
                ],
              ),
            )
          : Scaffold(
              body: body,
              bottomNavigationBar: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _DownloadStrip(),
                  NavigationBar(
                    selectedIndex: _index,
                    onDestinationSelected: _select,
                    labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
                    destinations: [
                      for (final d in destinations)
                        NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
                    ],
                  ),
                ],
              ),
            ),
    );
  }
}

class _RailLogo extends StatelessWidget {
  const _RailLogo();

  @override
  Widget build(BuildContext context) =>
      const Text('GF2', style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.accent));
}

/// Thanh tiến độ mảnh khi đang tải ảnh nền.
class _DownloadStrip extends StatelessWidget {
  const _DownloadStrip();

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return ListenableBuilder(
      listenable: app.offline,
      builder: (context, _) {
        final dl = app.offline;
        if (!dl.running) return const SizedBox.shrink();
        return Tooltip(
          message: app.s.t('downloading_pack', {
            'pack': dl.current == null ? '' : app.s.t('pack_${dl.current!.name}'),
            'd': dl.done,
            't': dl.total,
          }),
          child: LinearProgressIndicator(
            value: dl.preparing ? null : dl.fraction,
            minHeight: 2,
            backgroundColor: Colors.transparent,
          ),
        );
      },
    );
  }
}
