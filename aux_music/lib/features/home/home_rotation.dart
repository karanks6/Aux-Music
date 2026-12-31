import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/models/track.dart';

/// Keep the selection history fixed while shelves load or the UI rebuilds.
/// Persist the *next* round as soon as a selection is displayed, since the OS
/// can terminate the process without a final lifecycle notification.
class HomeRotation {
  HomeRotation();

  static const size = 25;
  final _last = <String, List<String>>{};
  final _older = <String, List<String>>{};
  // Hold the actual cards in memory so new plays, likes and tab changes
  // don't re-rank an already loaded row. Only IDs are written to disk.
  final _displayed = <String, List<Track>>{};
  List<Track>? displayed(String title) => _displayed[title];
  List<String> _ids(List<Track> tracks) => tracks.map((t) => t.id).toList();
  // Keep fallback candidates across tab changes, only for this session.
  final pools = <String, List<Track>>{};
  final relatedPools = <String, List<Track>>{};
  int _round = 0;
  int get round => _round;
  File? _file;
  Future<void> _writes = Future.value();

  static Future<HomeRotation> load(String user, {Directory? root}) async {
    final rotation = HomeRotation();
    try {
      final dir = root ?? await getApplicationSupportDirectory();
      final account = base64Url.encode(utf8.encode(user));
      final file = File(p.join(dir.path, 'home', '$account.json'));
      rotation._file = file;
      if (!await file.exists()) return rotation;
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      Map<String, List<String>> rows(String key) => {
            for (final row in (data[key] as Map<String, dynamic>).entries)
              if (row.value is List)
                row.key: (row.value as List)
                    .whereType<String>()
                    .toSet()
                    .take(size)
                    .toList(),
          };
      final last = rows('last');
      final older = rows('older');
      rotation._round = (data['round'] as int).clamp(0, 1000000000);
      rotation._last.addAll(last);
      rotation._older.addAll(older);
    } catch (_) {
      debugPrint('Home history unavailable. Starting a fresh rotation.');
    }
    return rotation;
  }

  Future<void> record(Map<String, List<Track>> displayed) {
    var changed = false;
    for (final entry in displayed.entries) {
      if (entry.value.isEmpty || _displayed.containsKey(entry.key)) continue;
      _displayed[entry.key] = entry.value.take(size).toList(growable: false);
      changed = true;
    }
    final file = _file;
    if (!changed || file == null) return _writes;
    final snapshot = jsonEncode({
      'round': _round + 1,
      'last': {
        ..._last,
        for (final entry in _displayed.entries) entry.key: _ids(entry.value),
      },
      'older': {
        ..._older,
        for (final key in _displayed.keys) key: _last[key] ?? const <String>[]
      },
    });
    return _writes = _writes.then((_) async {
      await file.parent.create(recursive: true);
      final pending = File('${file.path}.tmp');
      await pending.writeAsString(snapshot, flush: true);
      await pending.rename(file.path);
    }).catchError((Object _) {
      debugPrint('Unable to save Home history.');
    });
  }

  void advance() {
    if (_displayed.isEmpty) return;
    for (final entry in _displayed.entries) {
      _older[entry.key] = _last[entry.key] ?? const [];
      _last[entry.key] = _ids(entry.value);
    }
    _displayed.clear();
    _round++;
  }

  List<Track> select(String title, Iterable<Track> ranked) {
    final current = _displayed[title];
    if (current != null) return current;
    final last = _last[title] ?? const <String>[];
    final older = _older[title] ?? const <String>[];
    final recent = {...last, ...older};
    final available = <String, Track>{};
    for (final track in ranked) {
      available.putIfAbsent(track.id, () => track);
    }
    final result = available.values
        .where((track) => !recent.contains(track.id))
        .take(size)
        .toList();
    if (result.length == size) return result;

    // A small playlist may have fewer than 25 alternatives. Reuse older
    // choices first and move the previous leading cards out of the way.
    final shift = math.min(5, math.max(1, last.length ~/ 2));
    final recycled = [
      ...older.where((id) => !last.contains(id)),
      ...last.skip(shift),
      ...last.take(shift),
    ];
    for (final id in recycled) {
      final track = available[id];
      if (track != null) result.add(track);
      if (result.length == size) break;
    }
    return result;
  }
}
