import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'json_files.dart';
import 'net.dart';

/// Bộ nhớ đệm file theo URL (ảnh, âm thanh) lưu vĩnh viễn trên đĩa.
/// - Tên file = md5(url) + đuôi file.
/// - Giới hạn số lượt tải song song.
/// - Gộp các yêu cầu trùng URL.
class FileCache {
  FileCache(this.label, {int maxConcurrent = 8})
      : maxConcurrent = maxConcurrent < 1 ? 1 : maxConcurrent;

  final String label;
  final int maxConcurrent;

  Directory? _dir;
  final Set<String> _have = <String>{};
  final Map<String, (int, Future<File?>)> _inflight = {};

  /// Tăng mỗi lần clear(): lượt tải bắt đầu trước khi xoá mà xong sau khi xoá
  /// thì tự huỷ file của nó, không làm dữ liệu đã xoá mọc lại.
  int _clearGen = 0;
  final Map<String, String> _nameCache = {};
  final Net _net = Net();
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  bool get isReady => _dir != null;
  int get count => _have.length;
  String get path => _dir?.path ?? '';

  Future<void> init(String dirPath) async {
    final dir = Directory(dirPath);
    await dir.create(recursive: true);
    _have.clear();
    await for (final e in dir.list(followLinks: false)) {
      if (e is File) {
        final name = p.basename(e.path);
        var empty = false;
        try {
          empty = await e.length() == 0;
        } catch (_) {
          empty = true;
        }
        if (name.endsWith('.part') || empty) {
          try {
            await e.delete();
          } catch (_) {}
        } else {
          _have.add(name);
        }
      }
    }
    _dir = dir;
  }

  static String _extOf(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? url.toLowerCase();
    for (final ext in const ['.png', '.jpg', '.jpeg', '.gif', '.webp', '.wav', '.mp3', '.ogg', '.m4a']) {
      if (path.endsWith(ext)) return ext;
    }
    return '';
  }

  String fileName(String url) => _nameCache.putIfAbsent(
        url,
        () => '${md5.convert(utf8.encode(url))}${_extOf(url)}',
      );

  File fileFor(String url) => File(p.join(_dir?.path ?? '', fileName(url)));

  bool has(String url) {
    if (_dir == null || !_have.contains(fileName(url))) return false;
    // File 0 byte / đã bị xoá ngoài app thì coi như chưa có, tải lại.
    try {
      if (fileFor(url).lengthSync() > 0) return true;
    } catch (_) {}
    _have.remove(fileName(url));
    try {
      fileFor(url).deleteSync();
    } catch (_) {}
    return false;
  }

  File? localFile(String url) => has(url) ? fileFor(url) : null;

  /// Trả về file trên đĩa (tải về nếu chưa có). Null nếu tải lỗi.
  Future<File?> ensure(String url) {
    if (url.isEmpty || _dir == null) return Future<File?>.value(null);
    if (has(url)) return Future<File?>.value(fileFor(url));
    final existing = _inflight[url];
    if (existing != null && existing.$1 == _clearGen) return existing.$2;
    final gen = _clearGen;
    late final Future<File?> f;
    f = () async {
      try {
        return await _download(url, gen);
      } finally {
        if (identical(_inflight[url]?.$2, f)) _inflight.remove(url);
      }
    }();
    _inflight[url] = (gen, f);
    return f;
  }

  Future<File?> _download(String url, int gen) async {
    await _acquire();
    try {
      if (gen != _clearGen) return null; // đã clear trong lúc chờ lượt
      final bytes = await _net.getBytes(url, attempts: 2);
      if (bytes.isEmpty || gen != _clearGen) return null;
      final file = fileFor(url);
      await writeBytesAtomic(file.path, bytes);
      if (gen != _clearGen) {
        // Clear chạy trong lúc ghi: xoá file vừa ghi, không để mọc lại.
        try {
          await file.delete();
        } catch (_) {}
        return null;
      }
      _have.add(fileName(url));
      return file;
    } catch (_) {
      return null;
    } finally {
      _release();
    }
  }

  Future<void> _acquire() {
    if (_active < maxConcurrent) {
      _active++;
      return Future<void>.value();
    }
    final c = Completer<void>();
    _waiters.add(c);
    return c.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
    } else {
      _active--;
    }
  }

  Future<int> diskUsage() async {
    final dir = _dir;
    if (dir == null || !await dir.exists()) return 0;
    var total = 0;
    await for (final e in dir.list(followLinks: false)) {
      if (e is File) {
        try {
          total += await e.length();
        } catch (_) {}
      }
    }
    return total;
  }

  Future<void> clear() async {
    _clearGen++;
    _have.clear();
    final dir = _dir;
    if (dir == null) return;
    if (await dir.exists()) {
      await for (final e in dir.list(followLinks: false)) {
        try {
          await e.delete(recursive: true);
        } catch (_) {}
      }
    }
  }
}

/// Bộ đệm dùng chung cho cả app.
/// (Không đặt tên `imageCache` để tránh trùng với biến toàn cục của Flutter.)
final FileCache imageFiles = FileCache('images', maxConcurrent: 8);
final FileCache audioFiles = FileCache('audio', maxConcurrent: 3);
