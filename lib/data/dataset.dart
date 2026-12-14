import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../config.dart';
import '../core/json_files.dart';
import '../core/json_merge.dart';
import 'normalize.dart';

/// Tên file trong một bộ dữ liệu (data/zh hoặc data/vi).
///
/// ```
/// manifest.json        phiên bản + md5 từng file (app dùng để cập nhật)
/// category.json        cây danh mục + bộ lọc (tên tab, tên bộ lọc...)
/// dolls.json           danh sách nhân vật (rút gọn, tự sinh từ dolls/*.json)
/// dolls/<id>.json      chi tiết 1 nhân vật
/// weapons.json         danh sách + chi tiết vũ khí
/// world.json           danh sách bài "Thiết lập thế giới" (tự sinh từ world/*.json)
/// world/<id>.json      nội dung 1 bài (chương/đoạn)
/// media.json           "Tư liệu khác": PV, radio, hình nền
/// ui.json              (tuỳ chọn, chỉ bản vi) ghi đè nhãn giao diện
/// ```
class DatasetFiles {
  DatasetFiles._();

  static const String manifest = 'manifest.json';
  static const String category = 'category.json';
  static const String dolls = 'dolls.json';
  static const String dollsDir = 'dolls';
  static const String weapons = 'weapons.json';
  static const String world = 'world.json';
  static const String worldDir = 'world';
  static const String media = 'media.json';
  static const String ui = 'ui.json';

  static String doll(int id) => '$dollsDir/$id.json';
  static String worldItem(int id) => '$worldDir/$id.json';
}

class PackResult {
  PackResult({required this.files, required this.errors, required this.version});
  final int files;
  final List<String> errors;
  final String version;
}

dynamic _readSync(File f) => jsonDecode(f.readAsStringSync());

List<File> _jsonFilesIn(Directory dir) {
  if (!dir.existsSync()) return const [];
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.toLowerCase().endsWith('.json'))
      .toList();
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

/// Đọc các file chi tiết `<id>.json` trong [subDir], kiểm tra chặt:
/// JSON phải là object, id trong file khớp tên file, không trùng id.
/// Mọi vấn đề đều gom vào [errors] để pack dừng hẳn thay vì đóng gói thiếu.
List<Map<String, dynamic>> _readDetails(
  String dir,
  String subDir,
  List<String> errors,
) {
  final files = _jsonFilesIn(Directory(p.join(dir, subDir)));
  if (files.isEmpty) {
    errors.add('$subDir/: không có file chi tiết nào');
    return const [];
  }
  final out = <Map<String, dynamic>>[];
  final seen = <int, String>{};
  for (final f in files) {
    final rel = p.relative(f.path, from: dir).replaceAll(r'\', '/');
    final fileId = int.tryParse(p.basenameWithoutExtension(f.path));
    if (fileId == null) {
      errors.add('$rel: tên file không phải id số');
      continue;
    }
    dynamic decoded;
    try {
      decoded = _readSync(f);
    } catch (e) {
      errors.add('$rel: $e');
      continue;
    }
    if (decoded is! Map) {
      errors.add('$rel: JSON không phải object');
      continue;
    }
    final m = jMap(decoded);
    final id = jInt(m['id']);
    if (id != fileId) {
      errors.add('$rel: id trong file ($id) lệch tên file ($fileId)');
      continue;
    }
    if (seen.containsKey(id)) {
      errors.add('$rel: trùng id $id với ${seen[id]}');
      continue;
    }
    seen[id] = rel;
    out.add(m);
  }
  return out;
}

/// Sinh lại file danh sách (dolls.json, world.json) từ các file chi tiết,
/// rồi ghi manifest.json (md5 từng file). Dùng sau khi dịch xong.
/// Có bất kỳ file lỗi nào là ném lỗi và KHÔNG ghi index/manifest mới,
/// tránh đóng gói bộ dữ liệu thiếu rồi app xóa file tốt ở máy người dùng.
Future<PackResult> packDataset(String dir, {required String lang}) async {
  final errors = <String>[];
  final root = Directory(dir);
  if (!root.existsSync()) {
    throw ArgumentError('Không tìm thấy thư mục $dir');
  }

  final dollDetails = _readDetails(dir, DatasetFiles.dollsDir, errors);
  final worlds = _readDetails(dir, DatasetFiles.worldDir, errors);
  if (errors.isNotEmpty) {
    throw StateError('Đóng gói thất bại, chưa ghi gì:\n  ${errors.join('\n  ')}');
  }

  final dollOrder = _existingOrder(p.join(dir, DatasetFiles.dolls));
  dollDetails.sort((a, b) => _orderCompare(dollOrder, jInt(a['id']), jInt(b['id'])));
  await writeJsonFile(p.join(dir, DatasetFiles.dolls), {
    'items': [for (final d in dollDetails) Normalizer.dollIndexEntry(d)],
  });

  final worldOrder = _existingOrder(p.join(dir, DatasetFiles.world));
  worlds.sort((a, b) => _orderCompare(worldOrder, jInt(a['id']), jInt(b['id'])));
  await writeJsonFile(p.join(dir, DatasetFiles.world), {
    'items': [for (final w in worlds) Normalizer.worldIndexEntry(w)],
  });

  final version = await writeManifest(dir, lang: lang, errors: errors);
  final manifest = jMap(_readSync(File(p.join(dir, DatasetFiles.manifest))));
  return PackResult(files: jMap(manifest['files']).length, errors: errors, version: version);
}

Map<int, int> _existingOrder(String indexPath) {
  final f = File(indexPath);
  if (!f.existsSync()) return const {};
  try {
    final items = jMapList(jMap(_readSync(f))['items']);
    return {for (var i = 0; i < items.length; i++) jInt(items[i]['id']): i};
  } catch (_) {
    return const {};
  }
}

int _orderCompare(Map<int, int> order, int a, int b) {
  final oa = order[a];
  final ob = order[b];
  if (oa != null && ob != null) return oa.compareTo(ob);
  if (oa != null) return -1;
  if (ob != null) return 1;
  return b.compareTo(a); // mới nhất (id lớn) lên trước
}

/// Ghi manifest.json: version (thời điểm), md5 + kích thước từng file.
Future<String> writeManifest(
  String dir, {
  required String lang,
  List<String>? errors,
  Map<String, dynamic>? extra,
}) async {
  final files = <String, String>{};
  final root = Directory(dir);
  final entries = root.listSync(recursive: true, followLinks: false).whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  final invalid = <String>[];
  for (final f in entries) {
    final rel = p.relative(f.path, from: dir).replaceAll(r'\', '/');
    if (!rel.toLowerCase().endsWith('.json') || rel == DatasetFiles.manifest) continue;
    final bytes = f.readAsBytesSync();
    try {
      jsonDecode(utf8.decode(bytes));
    } catch (e) {
      invalid.add('$rel: JSON lỗi – $e');
      continue;
    }
    files[rel] = md5Hex(bytes);
  }
  // File lỗi mà vẫn ghi manifest thì app sẽ xóa file đó ở máy người dùng.
  if (invalid.isNotEmpty) {
    errors?.addAll(invalid);
    throw StateError('Không ghi manifest vì có JSON lỗi:\n  ${invalid.join('\n  ')}');
  }
  if (files.isEmpty) {
    throw StateError('Không ghi manifest: $dir không có file JSON nào');
  }
  final version = DateTime.now().toUtc().toIso8601String();
  await writeJsonFile(p.join(dir, DatasetFiles.manifest), {
    'schema': AppConfig.dataSchema,
    'lang': lang,
    'version': version,
    ...?extra,
    'files': files,
  });
  return version;
}
