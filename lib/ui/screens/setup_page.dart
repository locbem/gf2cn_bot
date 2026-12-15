import 'package:flutter/material.dart';

import '../../data/scrape_runner.dart';
import '../../data/scraper.dart';
import '../../state/app_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/offline_packs.dart';

enum _Phase { intro, wiki, translation, images, error }

enum _StepState { waiting, running, done, skipped }

/// Màn hình thiết lập lần đầu (hoặc tải lại dữ liệu từ wiki khi [refresh] = true).
class SetupPage extends StatefulWidget {
  const SetupPage({super.key, this.refresh = false});

  final bool refresh;

  @override
  State<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends State<SetupPage> {
  _Phase _phase = _Phase.intro;
  ScrapeProgress? _progress;
  String? _error;
  String? _warning;
  _StepState _wikiState = _StepState.waiting;
  _StepState _viState = _StepState.waiting;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    if (widget.refresh) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _run();
      });
    }
  }

  Future<void> _run() async {
    if (_running) return; // chống double-tap chạy 2 scrape cùng lúc
    _running = true;
    final app = AppScope.read(context);
    try {
      setState(() {
        _phase = _Phase.wiki;
        _error = null;
        _warning = null;
        _wikiState = _StepState.running;
        _viState = _StepState.waiting;
        _progress = null;
      });

      ScrapeProgress? last;
      await for (final p in ScrapeRunner.run(app.zhDir)) {
        last = p;
        if (mounted) setState(() => _progress = p);
      }
      if (!mounted) return;
      final result = last;
      if (result == null || result.stage != ScrapeStage.done) {
        // Wiki CN chặn kết nối (vd HTTP 405 trên PC): lần đầu mở app thì
        // dùng tạm dữ liệu tiếng Việt từ GitHub, không kẹt ở màn hình lỗi.
        if (!widget.refresh) {
          setState(() {
            _wikiState = _StepState.skipped;
            _phase = _Phase.translation;
            _viState = _StepState.running;
          });
          try {
            await app.syncTranslations(force: true);
          } catch (_) {}
          await app.reloadData();
          if (!mounted) return;
          if (app.data.hasData) {
            setState(() => _viState = _StepState.done);
            await app.offline.catalog();
            if (!mounted) return;
            setState(() => _phase = _Phase.images);
            return;
          }
        }
        setState(() {
          _phase = _Phase.error;
          _wikiState = _StepState.waiting;
          _error = result?.message ?? 'Unknown error';
        });
        return;
      }
      setState(() {
        _wikiState = _StepState.done;
        _warning = result.message;
        _phase = _Phase.translation;
        _viState = _StepState.running;
      });

      try {
        await app.syncTranslations(force: true);
        if (mounted) setState(() => _viState = _StepState.done);
      } catch (_) {
        if (mounted) setState(() => _viState = _StepState.skipped);
      }
      await app.reloadData();
      app.offline.invalidateCatalog();
      if (!mounted) return;

      if (widget.refresh) {
        app.offline.resumeIfNeeded();
        Navigator.of(context).pop(); // pop() bỏ qua PopScope
        return;
      }
      await app.offline.catalog();
      if (!mounted) return;
      setState(() => _phase = _Phase.images);
    } catch (e) {
      // Mọi lỗi (scrape/reload/catalog) đều về màn hình lỗi có nút thử lại,
      // không kẹt ở phase wiki/translation với nút Back bị khóa.
      if (!mounted) return;
      setState(() {
        _phase = _Phase.error;
        _error = '$e';
        if (_wikiState == _StepState.running) _wikiState = _StepState.waiting;
        if (_viState == _StepState.running) _viState = _StepState.skipped;
      });
    } finally {
      _running = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.s;
    return PopScope(
      // Chỉ khóa Back khi đang chạy; lỗi/intro/images đều thoát được.
      canPop: !_running,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      widget.refresh ? s.t('refresh_wiki') : 'GF2 Wiki',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 20),
                    if (_phase == _Phase.intro) ..._intro(app) else ..._progressWidgets(app),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _intro(AppController app) {
    final s = app.s;
    return [
      Text(s.t('setup_lang'), style: const TextStyle(color: AppColors.textDim, fontSize: 13)),
      const SizedBox(height: 8),
      SegmentedButton<String>(
        segments: [
          ButtonSegment(value: 'vi', label: Text(s.t('lang_vi'))),
          ButtonSegment(value: 'zh', label: Text(s.t('lang_zh'))),
        ],
        selected: {app.lang},
        showSelectedIcon: false,
        onSelectionChanged: (v) => app.setLang(v.first),
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: AppColors.accent.withValues(alpha: 0.2),
          selectedForegroundColor: AppColors.accent,
          side: const BorderSide(color: AppColors.line),
        ),
      ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: _run,
        child: Text(s.t('setup_start')),
      ),
      const SizedBox(height: 8),
      Text(
        s.t('need_internet'),
        style: const TextStyle(color: AppColors.textFaint, fontSize: 12.5),
      ),
    ];
  }

  String _stageLabel(ScrapeStage st) {
    final s = AppScope.read(context).s;
    return switch (st) {
      ScrapeStage.category => s.t('stage_category'),
      ScrapeStage.dolls => s.t('stage_dolls'),
      ScrapeStage.weapons => s.t('stage_weapons'),
      ScrapeStage.world => s.t('stage_world'),
      ScrapeStage.media => s.t('stage_media'),
      ScrapeStage.saving => s.t('stage_saving'),
      ScrapeStage.done => s.t('stage_done'),
      ScrapeStage.error => s.t('setup_failed'),
    };
  }

  List<Widget> _progressWidgets(AppController app) {
    final s = app.s;

    if (_phase == _Phase.error) {
      return [
        Text(
          '${s.t('setup_failed')}\n$_error',
          style: const TextStyle(color: Colors.redAccent, height: 1.5),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(onPressed: _run, child: Text(s.t('retry'))),
        ),
      ];
    }

    if (_phase == _Phase.images) {
      return [
        AppCard(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: OfflinePackPanel(
            setupMode: true,
            onDone: () => app.markSetupDone(),
          ),
        ),
      ];
    }

    // Đang tải wiki hoặc bản dịch: một dòng trạng thái + thanh tiến trình.
    final p = _progress;
    final String line;
    final double? fraction;
    if (_phase == _Phase.translation) {
      line = s.t('setup_step_vi');
      fraction = null;
    } else if (p == null) {
      line = s.t('setup_step_wiki');
      fraction = null;
    } else {
      line = p.total > 1 ? '${_stageLabel(p.stage)} · ${p.done}/${p.total}' : _stageLabel(p.stage);
      fraction = (p.stage.index + p.fraction) / ScrapeStage.done.index;
    }

    final muted = _viState == _StepState.skipped
        ? s.t('vi_skipped')
        : (_warning != null && _warning!.isNotEmpty ? _warning! : null);

    return [
      Text(line),
      const SizedBox(height: 10),
      LinearProgressIndicator(value: fraction, minHeight: 3),
      if (muted != null) ...[
        const SizedBox(height: 8),
        Text(muted, style: const TextStyle(color: AppColors.textDim, fontSize: 13)),
      ],
    ];
  }
}
