import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/file_cache.dart';
import '../data/image_catalog.dart';

/// Tải hàng loạt để xem offline: ảnh cơ bản, ảnh chi tiết, ảnh động, lồng tiếng.
/// Người dùng chọn gói nào cần tải; chạy nền, tạm dừng/tiếp tục được.
/// (Ngoài ra mọi ảnh/voice đã xem/nghe đều tự được lưu lại.)
class OfflineDownloader extends ChangeNotifier {
  OfflineDownloader({required this.zhDir, required SharedPreferences prefs}) : _prefs = prefs;

  static const String _prefKey = 'offline_packs';

  final String zhDir;
  final SharedPreferences _prefs;

  bool running = false;
  bool preparing = false;
  OfflinePack? current;
  int done = 0;
  int total = 0;
  int failed = 0;

  /// Thống kê theo gói: đã lưu / tổng.
  final Map<OfflinePack, int> packDone = {};
  final Map<OfflinePack, int> packTotal = {};

  int _runId = 0;
  Timer? _notifyTimer;
  OfflineSets? _sets;
  int _catalogGen = 0;
  Future<OfflineSets>? _catalogFuture;
  int _countsGen = 0;

  static FileCache cacheFor(OfflinePack pack) => pack.isAudio ? audioFiles : imageFiles;

  /// Các gói người dùng đã chọn tải.
  Set<OfflinePack> get selected {
    final names = _prefs.getStringList(_prefKey) ?? const [];
    return {
      for (final n in names)
        for (final p in OfflinePack.values)
          if (p.name == n) p,
    };
  }

  Future<void> _saveSelected(Set<OfflinePack> packs) =>
      _prefs.setStringList(_prefKey, [for (final p in OfflinePack.values) if (packs.contains(p)) p.name]);

  bool get isComplete => total > 0 && !running && failed == 0 && done >= total;
  double get fraction => total == 0 ? 0 : (done / total).clamp(0.0, 1.0).toDouble();

  Future<OfflineSets> catalog({bool refresh = false}) async {
    if (_sets != null && !refresh) return _sets!;
    final pending = _catalogFuture;
    if (pending != null && !refresh) return pending;
    final gen = ++_catalogGen;
    final f = OfflineCatalog.collect(zhDir);
    _catalogFuture = f;
    try {
      final sets = await f;
      // Chỉ lần quét mới nhất mới được ghi đè (invalidate giữa chừng không bị mất).
      if (gen == _catalogGen) _sets = sets;
      return sets;
    } finally {
      if (identical(_catalogFuture, f)) _catalogFuture = null;
    }
  }

  /// Gọi khi dữ liệu wiki thay đổi.
  void invalidateCatalog() {
    _catalogGen++;
    _sets = null;
    _catalogFuture = null;
  }

  /// Cập nhật thống kê đã lưu / tổng cho từng gói (không tải gì).
  Future<void> refreshCounts() async {
    final gen = ++_countsGen;
    try {
      final sets = await catalog();
      if (gen != _countsGen) return; // đã có lần đếm mới hơn
      for (final p in OfflinePack.values) {
        final list = sets.of(p);
        final cache = cacheFor(p);
        packTotal[p] = list.length;
        final counted = list.where(cache.has).length;
        // Đang tải thì worker có thể vừa cộng thêm sau lúc đếm: giữ số lớn hơn.
        final current = packDone[p] ?? 0;
        packDone[p] = running && current > counted ? current : counted;
      }
      notifyListeners();
    } catch (_) {
      // Đếm lỗi (dữ liệu hỏng...) thì giữ số cũ, không làm sập màn hình.
    }
  }

  /// Bắt đầu tải các gói [packs] (lưu lại lựa chọn). Truyền tập rỗng = không tải.
  Future<void> start(Set<OfflinePack> packs) async {
    // Cấp runId trước mọi await: bấm đúp / pause giữa chừng đều thắng đợt cũ.
    final runId = ++_runId;
    running = packs.isNotEmpty;
    preparing = packs.isNotEmpty;
    current = null;
    total = 0;
    done = 0;
    failed = 0;
    notifyListeners();
    try {
      await _saveSelected(packs);
      if (runId != _runId || packs.isEmpty) return;

      final sets = await catalog();
      if (runId != _runId) return;

      // Tổng quan + danh sách cần tải theo thứ tự gói.
      final order = [for (final p in OfflinePack.values) if (packs.contains(p)) p];
      final pending = <(OfflinePack, String)>[];
      for (final p in order) {
        final list = sets.of(p);
        final cache = cacheFor(p);
        var have = 0;
        for (final u in list) {
          if (cache.has(u)) {
            have++;
          } else {
            pending.add((p, u));
          }
        }
        packTotal[p] = list.length;
        packDone[p] = have;
        total += list.length;
        done += have;
      }
      preparing = false;
      notifyListeners();

      var next = 0;
      Future<void> worker() async {
        while (runId == _runId) {
          final i = next++;
          if (i >= pending.length) return;
          final (pack, url) = pending[i];
          current = pack;
          final file = await cacheFor(pack).ensure(url);
          if (runId != _runId) return;
          if (file == null) {
            failed++;
          } else {
            done++;
            packDone[pack] = (packDone[pack] ?? 0) + 1;
          }
          _scheduleNotify();
        }
      }

      await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    } catch (_) {
      // Lỗi lưu lựa chọn / quét catalog: tính là 1 lượt lỗi, không kẹt "đang chạy".
      if (runId == _runId) failed++;
    } finally {
      if (runId == _runId) {
        running = false;
        preparing = false;
        current = null;
        _notifyTimer?.cancel();
        notifyListeners();
      }
    }
  }

  /// Tiếp tục tải các gói đã chọn (gọi khi mở app).
  void resumeIfNeeded() {
    final packs = selected;
    if (packs.isNotEmpty && !running) unawaited(start(packs));
  }

  void pause() {
    _runId++;
    running = false;
    preparing = false;
    current = null;
    _notifyTimer?.cancel();
    notifyListeners();
  }

  /// Bỏ chọn tất cả (dừng tải nền khi mở app).
  Future<void> clearSelection() async {
    pause();
    // Xoá xong không được còn báo "đã tải xong" của đợt trước.
    total = 0;
    done = 0;
    failed = 0;
    for (final p in OfflinePack.values) {
      packDone[p] = 0;
    }
    notifyListeners();
    await _saveSelected(const {});
  }

  void _scheduleNotify() {
    if (_notifyTimer?.isActive ?? false) return;
    _notifyTimer = Timer(const Duration(milliseconds: 350), notifyListeners);
  }

  @override
  void dispose() {
    _notifyTimer?.cancel();
    super.dispose();
  }
}
