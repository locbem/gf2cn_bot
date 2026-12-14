import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../config.dart';
import '../../core/json_merge.dart';
import '../../state/app_controller.dart';
import '../../state/app_update.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/offline_packs.dart';
import 'setup_page.dart';

String formatTime(String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return iso;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.s;
    return Scaffold(
      appBar: AppBar(title: Text(s.t('settings'))),
      body: MaxWidth(
        maxWidth: 760,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 40),
          children: const [
            _LanguageSection(),
            _DisplaySection(),
            _TranslationSection(),
            _WikiSection(),
            _OfflineSection(),
            _FolderSection(),
            _UpdateSection(),
            _AboutSection(),
          ],
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [SectionLabel(title), ...children],
  );
}

class _LanguageSection extends StatelessWidget {
  const _LanguageSection();

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.s;
    return _Group(
      title: s.t('language'),
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: SegmentedButton<String>(
            segments: [
              ButtonSegment(
                value: 'vi',
                label: Text(s.t('lang_vi')),
                icon: const Text('VI'),
              ),
              ButtonSegment(
                value: 'zh',
                label: Text(s.t('lang_zh')),
                icon: const Text('中'),
              ),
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
        ),
      ],
    );
  }
}

class _DisplaySection extends StatelessWidget {
  const _DisplaySection();

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.s;
    return _Group(
      title: s.t('display'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Row(
            children: [
              Expanded(child: Text(s.t('text_size'))),
              Text(
                '${(app.textScale * 100).round()}%',
                style: const TextStyle(color: AppColors.textDim),
              ),
            ],
          ),
        ),
        Slider(
          value: app.textScale,
          min: 0.85,
          max: 1.4,
          divisions: 11,
          onChanged: app.setTextScale,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            '人形、武器、世界设定 – Nhân vật, vũ khí, thiết lập thế giới.',
            style: TextStyle(
              fontSize: 15 * app.textScale,
              height: 1.6,
              color: AppColors.textDim,
            ),
          ),
        ),
      ],
    );
  }
}

class _TranslationSection extends StatelessWidget {
  const _TranslationSection();

  Future<void> _editSource(BuildContext context) async {
    final app = AppScope.read(context);
    final s = app.s;
    final repo = TextEditingController(text: app.githubRepo);
    final branch = TextEditingController(text: app.githubBranch);
    final path = TextEditingController(text: app.githubPath);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.t('edit_source')),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: repo,
                decoration: InputDecoration(
                  labelText: s.t('repo'),
                  hintText: s.t('repo_hint'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: branch,
                decoration: InputDecoration(labelText: s.t('branch')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: path,
                decoration: InputDecoration(labelText: s.t('folder')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.t('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.t('save')),
          ),
        ],
      ),
    );
    if (ok == true) {
      await app.setSource(
        repo: repo.text,
        branch: branch.text,
        path: path.text,
      );
      if (context.mounted) await _check(context);
    }
    repo.dispose();
    branch.dispose();
    path.dispose();
  }

  Future<void> _check(BuildContext context) async {
    final app = AppScope.read(context);
    try {
      await app.syncTranslations(force: true);
    } catch (_) {
      // Thông báo lỗi đã được lưu trong app.viMessage.
    }
    if (context.mounted && app.viMessage != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(app.viMessage!)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.s;
    final version = jStr(app.data.viManifest['version']);
    final running = app.viStatus == SyncStatus.running;
    return _Group(
      title: s.t('translation'),
      children: [
        ListTile(
          title: Text(app.githubRepo),
          subtitle: Text(
            '${app.githubBranch} · ${app.githubPath.isEmpty ? '/' : app.githubPath}',
          ),
          trailing: IconButton(
            tooltip: s.t('edit_source'),
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _editSource(context),
          ),
        ),
        ListTile(
          title: Text(
            version.isEmpty
                ? s.t('translation_none')
                : s.t('translation_version', {'v': formatTime(version)}),
          ),
          subtitle: app.viMessage == null
              ? null
              : Text(
                  app.viMessage!,
                  style: TextStyle(
                    color: app.viStatus == SyncStatus.error
                        ? Colors.redAccent
                        : AppColors.textDim,
                  ),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              onPressed: running ? null : () => _check(context),
              icon: running
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_rounded),
              label: Text(
                running
                    ? (app.viSyncTotal > 0
                          ? '${s.t('syncing')} ${app.viSyncDone}/${app.viSyncTotal} (${(app.viSyncDone * 100 / app.viSyncTotal).round()}%)'
                          : s.t('syncing'))
                    : s.t('check_update'),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _WikiSection extends StatelessWidget {
  const _WikiSection();

  Future<void> _refresh(BuildContext context) async {
    final s = AppScope.read(context).s;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(s.t('refresh_wiki_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.t('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.t('confirm')),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const SetupPage(refresh: true)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.s;
    final m = app.data.zhManifest;
    final counts = jMap(m['counts']);
    return _Group(
      title: s.t('wiki_data'),
      children: [
        ListTile(
          title: Text(
            s.t('wiki_updated_at', {'t': formatTime(jStr(m['version']))}),
          ),
          subtitle: Text(
            s.t('wiki_counts', {
              'd': jInt(counts['dolls'], app.data.dolls.length),
              'w': jInt(counts['weapons'], app.data.weapons.length),
              's': jInt(counts['world'], app.data.world.length),
              'm': jInt(counts['media'], app.data.media.length),
            }),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              onPressed: () => _refresh(context),
              icon: const Icon(Icons.cloud_download_outlined),
              label: Text(s.t('refresh_wiki')),
            ),
          ),
        ),
      ],
    );
  }
}

class _OfflineSection extends StatelessWidget {
  const _OfflineSection();

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context).s;
    return _Group(
      title: s.t('offline_title'),
      children: const [OfflinePackPanel()],
    );
  }
}

class _FolderSection extends StatelessWidget {
  const _FolderSection();

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.s;
    return _Group(
      title: s.t('data_folder'),
      children: [
        ListTile(
          title: SelectableText(
            app.dataRoot,
            style: const TextStyle(fontSize: 13),
          ),
          trailing: Platform.isWindows || Platform.isLinux || Platform.isMacOS
              ? IconButton(
                  tooltip: s.t('open_folder'),
                  icon: const Icon(Icons.open_in_new_rounded),
                  onPressed: () => launchUrl(Uri.directory(app.dataRoot)),
                )
              : null,
        ),
      ],
    );
  }
}

enum _UpdateState { idle, checking, latest, available, downloading, error }

class _UpdateSection extends StatefulWidget {
  const _UpdateSection();

  @override
  State<_UpdateSection> createState() => _UpdateSectionState();
}

class _UpdateSectionState extends State<_UpdateSection> {
  _UpdateState _state = _UpdateState.idle;
  String? _newVersion;
  String? _error;
  double? _progress;

  bool get _busy =>
      _state == _UpdateState.checking || _state == _UpdateState.downloading;

  Future<void> _check() async {
    if (_busy) return;
    setState(() {
      _state = _UpdateState.checking;
      _error = null;
    });
    try {
      final v = await AppUpdate.check();
      if (!mounted) return;
      setState(() {
        _newVersion = v;
        _state = v == null ? _UpdateState.latest : _UpdateState.available;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _state = _UpdateState.error;
        _error = '$e';
      });
    }
  }

  Future<void> _install() async {
    if (_busy) return;
    if (!Platform.isAndroid) {
      await launchUrl(
        Uri.parse(AppUpdate.releaseUrl),
        mode: LaunchMode.externalApplication,
      );
      return;
    }
    setState(() {
      _state = _UpdateState.downloading;
      _progress = null;
      _error = null;
    });
    try {
      await AppUpdate.downloadAndInstall(
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      // Trình cài đặt của hệ thống đã mở; giữ trạng thái có bản mới
      // để người dùng bấm lại được nếu họ huỷ cài.
      setState(() => _state = _UpdateState.available);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _state = _UpdateState.error;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context).s;
    final String? status = switch (_state) {
      _UpdateState.latest => s.t('app_latest'),
      _UpdateState.available => s.t('app_update_available', {'v': _newVersion}),
      _UpdateState.downloading => s.t('downloading_update', {
        'p': _progress == null ? '' : '${(_progress! * 100).round()}%',
      }),
      _UpdateState.error => _error,
      _ => null,
    };
    return _Group(
      title: s.t('app_update'),
      children: [
        ListTile(
          title: Text(s.t('app_version', {'v': AppConfig.appVersion})),
          subtitle: status == null
              ? null
              : Text(
                  status,
                  style: TextStyle(
                    color: _state == _UpdateState.error
                        ? Colors.redAccent
                        : AppColors.textDim,
                  ),
                ),
        ),
        if (_state == _UpdateState.downloading)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: LinearProgressIndicator(value: _progress, minHeight: 6),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: _state == _UpdateState.available
                ? FilledButton.icon(
                    onPressed: _install,
                    icon: const Icon(Icons.download_rounded),
                    label: Text(
                      Platform.isAndroid
                          ? s.t('download_install', {'v': _newVersion})
                          : s.t('open_release_page'),
                    ),
                  )
                : FilledButton.tonalIcon(
                    onPressed: _busy ? null : _check,
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync_rounded),
                    label: Text(
                      _state == _UpdateState.checking
                          ? s.t('checking_update')
                          : s.t('check_app_update'),
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context).s;
    return _Group(
      title: s.t('about'),
      children: [
        ListTile(
          title: const Text('GF2 Wiki'),
          subtitle: Text(s.t('app_version', {'v': AppConfig.appVersion})),
        ),
        ListTile(
          title: Text(s.t('about_source')),
          subtitle: const Text('gf2-bbs.exiliumgf.com'),
          onTap: () => launchUrl(
            Uri.parse('https://gf2-bbs.exiliumgf.com'),
            mode: LaunchMode.externalApplication,
          ),
        ),
        ListTile(
          title: const Text('GitHub'),
          subtitle: const Text('locbem/gf2cn_bot'),
          onTap: () => launchUrl(
            Uri.parse('https://github.com/locbem/gf2cn_bot'),
            mode: LaunchMode.externalApplication,
          ),
        ),
      ],
    );
  }
}
