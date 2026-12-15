import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../config.dart';
import '../core/net.dart';

/// Cập nhật app trong app: kiểm tra phiên bản mới trên GitHub, tải bản cài
/// từ release "Wiki" (APK trên Android, bộ cài .exe trên Windows) rồi cài.
/// Không phải vào GitHub tải thủ công nữa.
class AppUpdate {
  AppUpdate._();

  static const String _pubspecUrl =
      'https://raw.githubusercontent.com/locbem/gf2cn_bot/main/pubspec.yaml';
  static const String apkUrl =
      'https://github.com/locbem/gf2cn_bot/releases/download/Wiki/gf2-wiki.apk';
  static const String windowsSetupUrl =
      'https://github.com/locbem/gf2cn_bot/releases/download/Wiki/gf2-wiki-windows-setup.exe';
  static const String releaseUrl =
      'https://github.com/locbem/gf2cn_bot/releases/tag/Wiki';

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

  /// Tải bản cài mới (báo tiến trình 0..1, null = không biết tổng dung
  /// lượng) rồi cài: Android mở trình cài đặt hệ thống, Windows chạy bộ
  /// cài im lặng rồi tự đóng app để bộ cài thay file và mở lại bản mới.
  /// Ném [NetException] khi lỗi.
  static Future<void> downloadAndInstall({
    void Function(double? progress)? onProgress,
  }) async {
    if (!Platform.isAndroid && !Platform.isWindows) {
      throw NetException('Chỉ hỗ trợ cài trực tiếp trên Android/Windows');
    }
    final url = Platform.isWindows ? windowsSetupUrl : apkUrl;
    final dir = await getApplicationSupportDirectory();
    final file = File(p.join(
      dir.path,
      Platform.isWindows ? 'gf2-wiki-update-setup.exe' : 'gf2-wiki-update.apk',
    ));
    final client = http.Client();
    try {
      final res = await client
          .send(http.Request('GET', Uri.parse(url))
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
      // Kiểm tra file tải về trông giống bản cài thật (> 1 MB, đúng chữ ký
      // đầu file: APK là zip "PK", .exe là "MZ") trước khi cài.
      final head = await file.openRead(0, 2).first;
      final magic = Platform.isWindows ? const [0x4D, 0x5A] : const [0x50, 0x4B];
      if (received < 1024 * 1024 ||
          head.length < 2 ||
          head[0] != magic[0] ||
          head[1] != magic[1]) {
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

    if (Platform.isWindows) {
      // Bộ cài Inno Setup chạy im lặng, tự đóng app đang mở, thay file
      // rồi mở lại bản mới (mục [Run] trong installer.iss).
      await Process.start(
        file.path,
        const [
          '/VERYSILENT',
          '/SUPPRESSMSGBOXES',
          '/NORESTART',
          '/CLOSEAPPLICATIONS',
        ],
        mode: ProcessStartMode.detached,
      );
      exit(0);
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
