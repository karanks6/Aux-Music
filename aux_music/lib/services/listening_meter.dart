import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import '../data/repositories/listening_history.dart';

/// Measures wall time while the player is ready and playing. Seeking and speed
/// changes do not add media-position deltas to the listener's time.
class ListeningMeter {
  ListeningMeter(this.history);
  final ListeningHistory history;
  final _elapsed = Stopwatch();
  MediaItem? _item;
  String? _user;
  DateTime? _start;
  Future<void> _writes = Future.value();
  Timer? _checkpoint;

  void update(String? user, MediaItem? item) {
    if (user == null || item?.id.startsWith('podcast:') == true) item = null;
    if (_item?.id == item?.id && _user == user) return;
    flush();
    _checkpoint?.cancel();
    _elapsed.stop();
    _user = user;
    _item = item;
    if (item != null) {
      _start = DateTime.now();
      _elapsed.start();
      _checkpoint = Timer.periodic(const Duration(seconds: 10), (_) => flush());
    }
  }

  void flush() {
    final elapsed = Duration(milliseconds: _elapsed.elapsedMilliseconds);
    final item = _item;
    final user = _user;
    final start = _start;
    _elapsed.reset();
    _start = DateTime.now();
    if (item == null ||
        user == null ||
        start == null ||
        elapsed == Duration.zero) {
      return;
    }
    _writes = _writes
        .then((_) => history.record(
            user,
            item.id,
            item.title,
            item.artist ?? 'Unknown artist',
            item.artUri?.toString(),
            start,
            elapsed))
        .catchError(
            (Object e) => debugPrint('Listening history write failed: $e'));
  }

  Future<void> close() {
    update(null, null);
    return _writes;
  }
}
