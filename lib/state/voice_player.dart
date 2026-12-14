import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import '../core/file_cache.dart';

/// Trình phát lồng tiếng dùng chung (chỉ phát 1 câu thoại một lúc).
/// File âm thanh được tải về bộ đệm trước khi phát → nghe lại không tốn mạng.
class VoicePlayer extends ChangeNotifier {
  VoicePlayer._() {
    _sub = _player.onPlayerStateChanged.listen((state) {
      _playing = state == PlayerState.playing;
      if (state == PlayerState.completed && _playingUrl != null && _playingUrl == _current) {
        // Câu ngắn phát xong trước khi toggle kịp dọn _loading cũng xoá sạch.
        _current = null;
        _loading = null;
        _playingUrl = null;
        _playing = false;
      }
      notifyListeners();
    });
  }

  static final VoicePlayer instance = VoicePlayer._();

  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<PlayerState>? _sub;
  String? _current;
  String? _loading;
  String? _playingUrl;
  bool _playing = false;

  /// Mỗi lần phát/dừng tăng 1: thao tác cũ hoàn thành muộn không được
  /// phát đè câu mới hay tự phát lại sau khi người dùng đã bấm dừng.
  int _gen = 0;

  bool isPlaying(String url) => _playing && _current == url;
  bool isLoading(String url) => _loading == url;

  /// Phát/dừng câu thoại. Trả về false nếu không phát được.
  Future<bool> toggle(String url) async {
    if (url.isEmpty) return false;
    if (_current == url && (_playing || _loading == url)) {
      await stop();
      return true;
    }
    final gen = ++_gen;
    _current = url;
    _loading = url;
    _playingUrl = null;
    notifyListeners();
    try {
      await _player.stop();
      if (gen != _gen) return true;
      final file = await audioFiles.ensure(url);
      if (gen != _gen) return true; // đã chọn câu khác / đã dừng
      _playingUrl = url;
      if (file != null) {
        await _player.play(DeviceFileSource(file.path));
      } else {
        await _player.play(UrlSource(url));
      }
      if (gen != _gen && _current == null) {
        // Bấm dừng trong lúc play() đang chạy: tắt hẳn, đừng phát tiếp.
        try {
          await _player.stop();
        } catch (_) {}
      }
      return true;
    } catch (_) {
      if (gen == _gen) {
        _current = null;
        _playingUrl = null;
      }
      return false;
    } finally {
      if (gen == _gen) {
        _loading = null;
        notifyListeners();
      }
    }
  }

  Future<void> stop() async {
    _gen++;
    _current = null;
    _loading = null;
    _playingUrl = null;
    _playing = false;
    notifyListeners();
    try {
      await _player.stop();
    } catch (_) {}
  }

  @override
  void dispose() {
    _sub?.cancel();
    _player.dispose();
    super.dispose();
  }
}
