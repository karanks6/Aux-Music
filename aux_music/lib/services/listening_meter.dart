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
  Object? _source;
  bool _counted = false;
  DateTime? _start;
  Future<void> _writes = Future.value();
  Timer? _checkpoint;

  void update(String? user, MediaItem? item,
      {Object? source,
      bool active = true,
      bool replay = false,
      bool continuing = false}) {
    if (user == null || item?.id.startsWith('podcast:') == true) item = null;
    source = item == null ? null : source ?? item;
    final changed = !identical(source, _source) || user != _user || replay;
    final playing = item != null && active;
    if (!changed && playing == _elapsed.isRunning) return;
    flush();
    _checkpoint?.cancel();
    _elapsed.stop();
    if (changed) _counted = false;
    if (continuing && !replay) _counted = true;
    _source = source;
    _user = user;
    _item = item;
    if (playing) {
      _start = DateTime.now();
      if (!_counted) {
        _counted = true;
        _record(user!, item, _start!, Duration.zero, startedPlay: true);
      }
      _elapsed.start();
      _checkpoint = Timer.periodic(const Duration(seconds: 10), (_) => flush());
    }
  }

  void flush() {
    if (!_elapsed.isRunning) return;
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
    _record(user, item, start, elapsed);
  }

  void _record(String user, MediaItem item, DateTime start, Duration elapsed,
      {bool startedPlay = false}) {
    _writes = _writes
        .then((_) => history.record(
            user,
            item.id,
            item.title,
            item.artist ?? 'Unknown artist',
            item.artUri?.toString(),
            start,
            elapsed,
            startedPlay: startedPlay))
        .catchError(
            (Object e) => debugPrint('Listening history write failed: $e'));
  }

  Future<void> close() {
    update(null, null);
    return _writes;
  }
}
