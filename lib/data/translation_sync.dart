import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/json_files.dart';
import '../core/json_merge.dart';
import '../core/net.dart';
import 'dataset.dart';

class GithubSource {
  const GithubSource({
    required this.repo,
    required this.branch,
    required this.path,
  });

  final String repo; // user/repo
  final String branch;
  final String path; // thư mục trong repo, vd: data/vi

  bool get isValid {
    if (!RegExp(r'^[\w.\-]+/[\w.\-]+$').hasMatch(repo)) return false;
    if (repo.split('/').any((s) => s == '.' || s == '..')) return false;
    // branch/path chèn thẳng vào URL nên chặn ký tự leo thư mục/cắt URL.
    bool bad(String s) =>
        s.contains('..') ||
        s.contains('?') ||
        s.contains('#') ||
        s.contains(r'\') ||
        s.contains(RegExp(r'\s'));
    return branch.trim().isNotEmpty && !bad(branch) && !bad(path);
  }

  String get _cleanPath {
    final s = path
        .trim()
        .replaceAll(r'\', '/')
        .replaceAll(RegExp(r'^/+|/+$'), '');
    return s.isEmpty ? '' : '$s/';
  }

  /// Các URL gốc theo thứ tự ưu tiên (raw GitHub, rồi CDN jsDelivr dự phòng).
  List<String> get baseUrls => [
    'https://raw.githubusercontent.com/$repo/$branch/$_cleanPath',
    'https://cdn.jsdelivr.net/gh/$repo@$branch/$_cleanPath',
  ];

  /// Chấp nhận: `user/repo`, `https://github.com/user/repo(.git)`, có/không dấu `/` cuối.
  static String normalizeRepo(String input) {
    var s = input.trim();
    s = s.replaceFirst(
      RegExp(r'^https?://(www\.)?github\.com/', caseSensitive: false),
      '',
    );
    s = s.replaceAll(RegExp(r'/+$'), '');
    s = s.replaceFirst(RegExp(r'\.git$'), '');
    s = s.replaceAll(RegExp(r'/+$'), '');
    final parts = s.split('/');
    if (parts.length >= 2) return '${parts[0]}/${parts[1]}';
    return s;
  }
}

class SyncResult {
  SyncResult({
    required this.updated,
    required this.version,
    this.downloaded = 0,
    this.message,
  });

  final bool updated;
  final String version;
  final int downloaded;
  final String? message;
}

/// Đồng bộ thư mục dữ liệu tiếng Việt với repo GitHub theo manifest.json:
/// chỉ tải những file có md5 thay đổi, xoá file không còn trong manifest.
class TranslationSync {
  TranslationSync({required this.localDir, Net? net}) : _net = net ?? Net();

  final String localDir;
  final Net _net;

  Future<SyncResult> sync(
    GithubSource source, {
    void Function(int done, int total)? onProgress,
  }) async {
    if (!source.isValid) {
      throw NetException('Repo GitHub không hợp lệ: "${source.repo}"');
    }
    final ts = DateTime.now().millisecondsSinceEpoch;
    final localManifest = jMap(
      await readJsonFile(p.join(localDir, DatasetFiles.manifest)),
    );
    final localFiles = jMap(localManifest['files']);
    final localVersion = jStr(localManifest['version']);

    Map<String, dynamic>? remote;
    Map<String, String> remoteFiles = {};
    String version = '';
    String? base;
    Object? lastError;
    for (final b in source.baseUrls) {
      try {
        final m = await _net.getJson('${b}manifest.json?t=$ts');
        if (m is! Map)
          throw const FormatException('manifest không phải object JSON');
        final r = Map<String, dynamic>.from(m);
        // Kiểm tra manifest TRƯỚC khi đụng vào file local: manifest rỗng/sai
        // repo/sai nhánh không được phép xoá sạch bản dịch đang có.
        final files = <String, String>{
          for (final e in jMap(r['files']).entries)
            if (isSafeRelativePath(e.key)) e.key: jStr(e.value),
        };
        final v = jStr(r['version']);
        if (jInt(r['schema']) != 1 ||
            jStr(r['lang']) != 'vi' ||
            v.isEmpty ||
            files.isEmpty ||
            files.values.any((h) => !RegExp(r'^[a-f0-9]{32}$').hasMatch(h))) {
          throw const FormatException(
            'manifest không hợp lệ (schema/lang/version/files)',
          );
        }
        // Version là mốc thời gian ISO nên so chuỗi được; bản cũ hơn bản
        // local (vd CDN còn cache cũ) thì bỏ, tránh downgrade + xoá file mới.
        if (localVersion.isNotEmpty && v.compareTo(localVersion) < 0) {
          throw FormatException(
            'manifest cũ hơn bản local ($v < $localVersion)',
          );
        }
        remote = r;
        remoteFiles = files;
        version = v;
        base = b;
        break;
      } catch (e) {
        lastError = e;
      }
    }
    if (remote == null || base == null) {
      throw NetException(
        'Không tải được manifest.json hợp lệ từ GitHub ($lastError)',
      );
    }

    final toFetch = <String>[];
    for (final e in remoteFiles.entries) {
      final f = File(joinRel(localDir, e.key));
      if (!f.existsSync() || jStr(localFiles[e.key]) != e.value) {
        toFetch.add(e.key);
      } else if (md5Hex(await f.readAsBytes()) != e.value) {
        // Manifest khớp nhưng file thật hỏng/cụt → tải lại.
        toFetch.add(e.key);
      }
    }

    if (toFetch.isEmpty && localVersion == version) {
      return SyncResult(updated: false, version: version);
    }

    await Directory(localDir).create(recursive: true);
    // Ưu tiên nguồn đã lấy được manifest, lỗi thì thử nguồn còn lại.
    final bases = [base, ...source.baseUrls.where((b) => b != base)];
    var done = 0;
    var next = 0;
    Object? failure;
    onProgress?.call(0, toFetch.length);

    Future<void> fetchOne(String rel) async {
      Object? err;
      // Sau mỗi lần sửa data, bot pack commit lại manifest/world.json;
      // CDN lan không đều nên file có thể lệch md5 trong ít phút.
      // Chờ rồi tải lại vài lần thay vì báo lỗi ngay.
      for (final delay in const [0, 5, 15, 30]) {
        if (delay > 0) await Future.delayed(Duration(seconds: delay));
        final bust = DateTime.now().millisecondsSinceEpoch;
        for (final b in bases) {
          try {
            final got = await _net.getBytes(
              '$b$rel?t=$bust',
              headers: const {'Cache-Control': 'no-cache'},
              timeout: const Duration(seconds: 60),
            );
            // Kiểm tra JSON hợp lệ + đúng md5 trong manifest trước khi ghi.
            jsonDecode(utf8.decode(got));
            if (md5Hex(got) != remoteFiles[rel]) {
              throw FormatException('md5 không khớp manifest: $rel');
            }
            await writeBytesAtomic(joinRel(localDir, rel), got);
            return;
          } catch (e) {
            err = e;
          }
        }
      }
      throw NetException('Không tải được $rel từ GitHub ($err)');
    }

    // 12 luồng tải song song; một file lỗi là dừng lấy file mới, chờ
    // các luồng đang chạy xong rồi mới ném lỗi đầu tiên.
    Future<void> worker() async {
      while (failure == null && next < toFetch.length) {
        final rel = toFetch[next++];
        try {
          await fetchOne(rel);
          done++;
          onProgress?.call(done, toFetch.length);
        } catch (e) {
          failure ??= e;
        }
      }
    }

    final workers = toFetch.length < 12 ? toFetch.length : 12;
    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    if (failure != null) throw failure!;

    // Xoá file cũ không còn trong manifest.
    final root = Directory(localDir);
    for (final f in root.listSync(recursive: true).whereType<File>()) {
      final rel = p.relative(f.path, from: localDir).replaceAll(r'\', '/');
      if (rel == DatasetFiles.manifest) continue;
      if (!remoteFiles.containsKey(rel)) {
        try {
          f.deleteSync();
        } catch (_) {}
      }
    }

    // Lưu manifest (dùng md5 từ remote để lần sau so sánh).
    await writeJsonFile(p.join(localDir, DatasetFiles.manifest), {
      ...remote,
      'files': remoteFiles,
    });
    return SyncResult(
      updated: true,
      version: version,
      downloaded: toFetch.length,
    );
  }

  void close() => _net.close();
}
