import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../core/json_files.dart';
import '../core/json_merge.dart';
import '../core/net.dart';
import 'dataset.dart';
import 'normalize.dart';
import 'wiki_api.dart';

/// Các giai đoạn tải dữ liệu.
enum ScrapeStage { category, dolls, weapons, world, media, saving, done, error }

class ScrapeProgress {
  const ScrapeProgress(this.stage, this.done, this.total, [this.message]);

  final ScrapeStage stage;
  final int done;
  final int total;
  final String? message;

  double get fraction => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0).toDouble();

  Map<String, Object?> toMap() => {
        'stage': stage.index,
        'done': done,
        'total': total,
        'message': message,
      };

  static ScrapeProgress fromMap(Map<dynamic, dynamic> m) => ScrapeProgress(
        ScrapeStage.values[(m['stage'] as int).clamp(0, ScrapeStage.values.length - 1).toInt()],
        m['done'] as int? ?? 0,
        m['total'] as int? ?? 0,
        m['message'] as String?,
      );
}

class ScrapeSummary {
  ScrapeSummary({
    required this.dolls,
    required this.weapons,
    required this.world,
    required this.media,
    required this.failures,
    this.reused = 0,
  });

  final int dolls;
  final int weapons;
  final int world;
  final int media;
  final List<String> failures;

  /// Số mục chi tiết dùng lại từ dữ liệu cũ (nội dung chi tiết không đổi
  /// sau khi so hash, hoặc lần đầu migrate chưa có mốc so).
  final int reused;

  @override
  String toString() =>
      'dolls=$dolls weapons=$weapons world=$world media=$media reused=$reused failures=${failures.length}';
}

/// Chạy [fn] cho từng phần tử với tối đa [concurrency] tác vụ song song.
Future<List<R>> pooledMap<T, R>(
  List<T> items,
  int concurrency,
  Future<R> Function(T item) fn, {
  void Function(int done)? onEach,
}) async {
  final results = List<R?>.filled(items.length, null);
  var next = 0;
  var done = 0;
  Future<void> worker() async {
    while (true) {
      final i = next++;
      if (i >= items.length) return;
      results[i] = await fn(items[i]);
      done++;
      onEach?.call(done);
    }
  }

  final workers = math.max(1, math.min(concurrency, items.length));
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  return [for (final r in results) r as R];
}

/// Hash nội dung một phần tử danh sách wiki (JSON chuẩn hoá: sắp xếp khoá
/// đệ quy), lưu trong manifest làm mốc đối chiếu.
String listItemHash(Object? item) => md5Hex(utf8.encode(jsonEncode(_canonical(item))));

/// Hash nội dung chi tiết đã chuẩn hoá của một mục. Mỗi lần cập nhật đều
/// gọi API chi tiết rồi so hash này với bản đang có: nhân vật cũ được bổ
/// sung nội dung sâu trong chi tiết (vd thêm Expansion Key) mà phần danh
/// sách không đổi vẫn bị phát hiện. Hash giống nhau thì giữ nguyên file cũ.
String detailHash(Object? detail) => listItemHash(detail);

Object? _canonical(Object? v) {
  if (v is Map) {
    final keys = [for (final k in v.keys) '$k']..sort();
    return {for (final k in keys) k: _canonical(v[k])};
  }
  if (v is List) return [for (final e in v) _canonical(e)];
  return v;
}

/// Đọc `listHashes` trong manifest của bộ dữ liệu cũ:
/// {dolls: {id: hash}, weapons: {...}, world: {...}}. Thiếu/hỏng → rỗng
/// (bản app cũ chưa có hash thì dùng lại file chi tiết đang có làm mốc).
Map<String, Map<String, String>> _oldListHashes(String outPath) {
  try {
    final f = File(p.join(outPath, DatasetFiles.manifest));
    if (!f.existsSync()) return const {};
    final m = jMap(jsonDecode(f.readAsStringSync()));
    final raw = jMap(m['listHashes']);
    return {
      for (final e in raw.entries)
        e.key: {
          for (final h in jMap(e.value).entries) h.key: '${h.value}',
        },
    };
  } catch (_) {
    return const {};
  }
}

/// Đọc file chi tiết cũ nếu còn dùng được (JSON object, id khớp).
Map<String, dynamic>? _oldDetail(String path, int id) {
  try {
    final f = File(path);
    if (!f.existsSync()) return null;
    final m = jMap(jsonDecode(f.readAsStringSync()));
    return jInt(m['id']) == id ? m : null;
  } catch (_) {
    return null;
  }
}

/// Tải wiki (tiếng Trung) và ghi ra [outDir] theo format chuẩn.
/// Mỗi lần cập nhật đều gọi API chi tiết từng mục và so hash nội dung
/// chi tiết với bản đang có, chỉ ghi đè mục nào khác. Lần đầu/migrate
/// (dữ liệu cũ chưa có hash trong manifest) thì tin file chi tiết đang
/// có, không tải lại toàn bộ.
///
/// Thuần Dart (không dùng Flutter) → chạy được trong isolate nền của app
/// lẫn tool dòng lệnh `dart run tool/gf2data.dart scrape`.
class WikiScraper {
  WikiScraper({required this.outDir, Net? net, this.concurrency = 12})
      : _net = net ?? Net();

  final String outDir;
  final int concurrency;
  final Net _net;

  Future<ScrapeSummary> run({void Function(ScrapeProgress p)? onProgress}) async {
    void report(ScrapeStage s, int d, int t, [String? m]) =>
        onProgress?.call(ScrapeProgress(s, d, t, m));

    // Chuẩn hoá đường dẫn: bỏ dấu / ở cuối để thư mục tạm là "anh em"
    // với thư mục đích, không nằm lọt vào trong nó (data/zh/ → data/zh/.tmp).
    final outPath = outDir.trim().replaceAll(RegExp(r'[/\\]+$'), '');
    if (outPath.isEmpty || outPath == '.' || outPath == '..') {
      throw ArgumentError('Thư mục đích không an toàn: "$outDir"');
    }

    final api = WikiApi(_net);
    final failures = <String>[];
    final oldHashes = _oldListHashes(outPath);
    // Dữ liệu cũ từ bản app trước chưa có hash: tin file chi tiết đang có,
    // lấy hash danh sách hiện tại làm mốc, khỏi tải lại toàn bộ một lần.
    final migrate = oldHashes.isEmpty;
    final newHashes = <String, Map<String, String>>{
      'dolls': {},
      'weapons': {},
      'world': {},
    };
    var reused = 0;
    var fetched = 0;
    final tmpDir = '$outPath.tmp';
    final tmp = Directory(tmpDir);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    tmp.createSync(recursive: true);

    try {
      // 1. Danh mục
      report(ScrapeStage.category, 0, 1);
      final rawCategory = await api.category();
      final category = Normalizer.category(rawCategory);
      // Normalizer có tab dự phòng nên phải xét cả dữ liệu thô: API trả
      // rỗng thì huỷ, không bịa danh mục rồi ghi đè dữ liệu cũ.
      if (jMapList(rawCategory['information']).isEmpty ||
          jMapList(category['sections']).isEmpty) {
        throw StateError('Wiki trả danh mục rỗng, giữ nguyên dữ liệu cũ');
      }
      await writeJsonFile(p.join(tmpDir, DatasetFiles.category), category);
      report(ScrapeStage.category, 1, 1);

      // 2. Nhân vật
      report(ScrapeStage.dolls, 0, 1);
      final dollList = await api.handbook(1);
      if (dollList.isEmpty) {
        throw StateError('Wiki trả danh sách nhân vật rỗng, giữ nguyên dữ liệu cũ');
      }
      final dolls = await pooledMap<Map<String, dynamic>, Map<String, dynamic>>(
        dollList,
        concurrency,
        (item) async {
          final id = jInt(item['hero_id']);
          newHashes['dolls']!['$id'] = listItemHash(item);
          final old = _oldDetail(p.join(outPath, DatasetFiles.doll(id)), id);
          if (migrate && old != null) {
            reused++;
            await writeJsonFile(p.join(tmpDir, DatasetFiles.doll(id)), old);
            return Normalizer.dollIndexEntry(old);
          }
          fetched++;
          Map<String, dynamic>? det;
          try {
            det = await api.heroDetail(id);
          } catch (e) {
            failures.add('doll $id: $e');
          }
          if (det == null && old != null) {
            // Tải chi tiết lỗi: giữ bản cũ, không ghi đè bằng bản rỗng ruột.
            reused++;
            await writeJsonFile(p.join(tmpDir, DatasetFiles.doll(id)), old);
            return Normalizer.dollIndexEntry(old);
          }
          final d = Normalizer.doll(item, det);
          if (old != null && detailHash(d) == detailHash(old)) {
            reused++;
            await writeJsonFile(p.join(tmpDir, DatasetFiles.doll(id)), old);
            return Normalizer.dollIndexEntry(old);
          }
          await writeJsonFile(p.join(tmpDir, DatasetFiles.doll(id)), d);
          return Normalizer.dollIndexEntry(d);
        },
        onEach: (n) => report(ScrapeStage.dolls, n, dollList.length),
      );
      await writeJsonFile(p.join(tmpDir, DatasetFiles.dolls), {'items': dolls});

      // 3. Vũ khí
      report(ScrapeStage.weapons, 0, 1);
      final weaponList = await api.handbook(2);
      if (weaponList.isEmpty) {
        throw StateError('Wiki trả danh sách vũ khí rỗng, giữ nguyên dữ liệu cũ');
      }
      final oldWeapons = <int, Map<String, dynamic>>{};
      try {
        final f = File(p.join(outPath, DatasetFiles.weapons));
        if (f.existsSync()) {
          for (final w in jMapList(jMap(jsonDecode(f.readAsStringSync()))['items'])) {
            oldWeapons[jInt(w['id'])] = w;
          }
        }
      } catch (_) {}
      final weapons = await pooledMap<Map<String, dynamic>, Map<String, dynamic>>(
        weaponList,
        concurrency + 2,
        (item) async {
          final id = jInt(item['weapon_id']);
          newHashes['weapons']!['$id'] = listItemHash(item);
          final old = oldWeapons[id];
          if (migrate && old != null) {
            reused++;
            return old;
          }
          fetched++;
          Map<String, dynamic>? det;
          try {
            det = await api.weaponDetail(id);
          } catch (e) {
            failures.add('weapon $id: $e');
          }
          if (det == null && old != null) {
            reused++;
            return old;
          }
          final w = Normalizer.weapon(item, det);
          if (old != null && detailHash(w) == detailHash(old)) {
            reused++;
            return old;
          }
          return w;
        },
        onEach: (n) => report(ScrapeStage.weapons, n, weaponList.length),
      );
      await writeJsonFile(p.join(tmpDir, DatasetFiles.weapons), {'items': weapons});

      final sections = jMapList(category['sections']);
      List<int> cidsOf(String key) {
        for (final s in sections) {
          if (s['key'] == key) return [for (final t in jMapList(s['tabs'])) jInt(t['cid'])];
        }
        return const [];
      }

      // 4. Thiết lập thế giới (type = 1)
      report(ScrapeStage.world, 0, 1);
      final worldRefs = <(int cid, Map<String, dynamic> item)>[];
      for (final cid in cidsOf('world')) {
        for (final it in await api.information(1, cid)) {
          worldRefs.add((cid, it));
        }
      }
      final worldIndex = await pooledMap<(int, Map<String, dynamic>), Map<String, dynamic>>(
        worldRefs,
        concurrency,
        (ref) async {
          final (cid, item) = ref;
          final id = jInt(item['id']);
          newHashes['world']!['$id'] = listItemHash(item);
          var old = _oldDetail(p.join(outPath, DatasetFiles.worldItem(id)), id);
          if (old != null && jInt(old['cid']) != cid) old = null;
          if (migrate && old != null) {
            reused++;
            await writeJsonFile(p.join(tmpDir, DatasetFiles.worldItem(id)), old);
            return Normalizer.worldIndexEntry(old);
          }
          fetched++;
          Map<String, dynamic>? det;
          try {
            det = await api.infoDetail(id, 1);
          } catch (e) {
            failures.add('world $id: $e');
          }
          if (det == null && old != null) {
            reused++;
            await writeJsonFile(p.join(tmpDir, DatasetFiles.worldItem(id)), old);
            return Normalizer.worldIndexEntry(old);
          }
          final w = Normalizer.world(item, det, cid);
          if (old != null && detailHash(w) == detailHash(old)) {
            reused++;
            await writeJsonFile(p.join(tmpDir, DatasetFiles.worldItem(id)), old);
            return Normalizer.worldIndexEntry(old);
          }
          await writeJsonFile(p.join(tmpDir, DatasetFiles.worldItem(id)), w);
          return Normalizer.worldIndexEntry(w);
        },
        onEach: (n) => report(ScrapeStage.world, n, worldRefs.length),
      );
      await writeJsonFile(p.join(tmpDir, DatasetFiles.world), {'items': worldIndex});

      // Lỗi chi tiết quá nhiều (API trục trặc/đổi format) thì huỷ cả đợt,
      // không thay dữ liệu tốt bằng dữ liệu rỗng ruột.
      final detailTotal = fetched;
      if (detailTotal > 0 && failures.length > detailTotal * 0.2) {
        throw StateError(
            'Tải chi tiết lỗi ${failures.length}/$detailTotal mục, giữ nguyên dữ liệu cũ');
      }

      // 5. Tư liệu khác (type = 2) – danh sách đã chứa đầy đủ nội dung
      final mediaCids = cidsOf('news');
      final media = <Map<String, dynamic>>[];
      for (var i = 0; i < mediaCids.length; i++) {
        report(ScrapeStage.media, i, mediaCids.length);
        for (final it in await api.information(2, mediaCids[i])) {
          media.add(Normalizer.media(it, mediaCids[i]));
        }
      }
      report(ScrapeStage.media, mediaCids.length, mediaCids.length);
      await writeJsonFile(p.join(tmpDir, DatasetFiles.media), {'items': media});

      // 6. Manifest + thay thế thư mục cũ
      report(ScrapeStage.saving, 0, 1);
      await writeManifest(tmpDir, lang: 'zh', extra: {
        'source': 'https://gf2-bbs.exiliumgf.com/wiki/category',
        'listHashes': newHashes,
        'counts': {
          'dolls': dolls.length,
          'weapons': weapons.length,
          'world': worldIndex.length,
          'media': media.length,
        },
      });
      // Đổi thư mục an toàn: dời bản cũ sang .bak trước, bản mới vào chỗ
      // xong xuôi mới xoá .bak; lỗi giữa chừng thì khôi phục bản cũ.
      final out = Directory(outPath);
      final bak = Directory('$outPath.bak');
      if (bak.existsSync()) bak.deleteSync(recursive: true);
      final hadOld = out.existsSync();
      if (hadOld) out.renameSync(bak.path);
      try {
        tmp.renameSync(outPath);
      } catch (_) {
        if (hadOld && !out.existsSync() && bak.existsSync()) {
          bak.renameSync(outPath);
        }
        rethrow;
      }
      try {
        if (bak.existsSync()) bak.deleteSync(recursive: true);
      } catch (_) {} // sót .bak cũng không sao, lần sau dọn
      report(ScrapeStage.saving, 1, 1);

      return ScrapeSummary(
        dolls: dolls.length,
        weapons: weapons.length,
        world: worldIndex.length,
        media: media.length,
        failures: failures,
        reused: reused,
      );
    } catch (e) {
      try {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      } catch (_) {}
      rethrow;
    } finally {
      _net.close();
    }
  }
}
