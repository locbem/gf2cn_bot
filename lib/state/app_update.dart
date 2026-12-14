import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../config.dart';
import '../core/net.dart';

/// Cập nhật app trong app (Android): kiểm tra phiên bản mới trên GitHub,
/// tải APK từ release "Translate" rồi mở trình cài đặt của hệ thống.
/// Không phải vào GitHub tải thủ công nữa.
class AppUpdate {
  AppUpdate._();

  static const String _pubspecUrl =
      'https://raw.githubusercontent.com/locbem/gf2cn_bot/main/pubspec.yaml';
  static const String apkUrl =
      'https://github.com/locbem/gf2cn_bot/releases/download/Translate/gf2-wiki-arm64-v8a.apk';
  static const String releaseUrl =
      'https://github.com/locbem/gf2cn_bot/releases/tag/Translate';

  /// Trả về số phiên bản mới (vd '1.2.0') nếu mới hơn bản đang chạy,
  /// null nếu đã là mới nhất. Ném [NetException] khi lỗi mạng/parse.
  static Future<String?> check() async {
    final net = Net();
    try {
      final bytes = await net.getBytes(
        '$_pubspecUrl?t=${DateTime.now().millisecondsSinceEpoch}',
        headers: const {'User-Agent': AppConfig.userAgent, 'Cache-Control': 'no-cache'},
        timeout: const Duration(seconds: 30),
        attempts: 2,
      );
      final m = RegExp(r'^version:\s*([0-9]+(?:\.[0-9]+)*)', multiLine: true)
          .firstMatch(utf8.decode(bytes));
      if (m == null) throw NetException('Không đọc được phiên bản mới nhất');
      final latest = m.group(1)!;
      return _isNewer(latest, AppConfig.appVersion) ? latest : null;
    } finally {
      net.close();
    }
  }

  static bool _isNewer(String a, String b) {
    final pa = a.split('.').map(int.parse).toList();
    final pb = b.split('.').map(int.parse).toList();
    for (var i = 0; i < pa.length || i < pb.length; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va > vb;
    }
    return false;
  }

  /// Tải APK (báo tiến trình 0..1, null = không biết tổng dung lượng)
  /// rồi mở trình cài đặt. Chỉ Android. Ném [NetException] khi lỗi.
  static Future<void> downloadAndInstall({
    void Function(double? progress)? onProgress,
  }) async {
    if (!Platform.isAndroid) {
      throw NetException('Chỉ hỗ trợ cài trực tiếp trên Android');
    }
    final dir = await getApplicationSupportDirectory();
    final file = File(p.join(dir.path, 'gf2-wiki-update.apk'));
    final client = http.Client();
    try {
      final res = await client
          .send(http.Request('GET', Uri.parse(apkUrl))
            ..headers['User-Agent'] = AppConfig.userAgent)
          .timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) {
        throw NetException('HTTP ${res.statusCode} khi tải bản cập nhật');
      }
      final total = res.contentLength ?? -1;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in res.stream) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(total > 0 ? received / total : null);
        }
      } finally {
        await sink.close();
      }
      // Kiểm tra file tải về trông giống APK thật (zip, > 1 MB) trước khi cài.
      final head = await file.openRead(0, 2).first;
      if (received < 1024 * 1024 || head.length < 2 || head[0] != 0x50 || head[1] != 0x4B) {
        throw NetException('File cập nhật tải về không hợp lệ');
      }
    } catch (e) {
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
      if (e is NetException) rethrow;
      throw NetException('Tải bản cập nhật thất bại: $e');
    } finally {
      client.close();
    }

    final result = await OpenFilex.open(
      file.path,
      type: 'application/vnd.android.package-archive',
    );
    if (result.type != ResultType.done) {
      throw NetException('Không mở được trình cài đặt: ${result.message}');
    }
  }
}
