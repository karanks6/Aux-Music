import 'package:drift/drift.dart';
import '../local/database.dart';

String calendarDay(DateTime local) => local.toIso8601String().substring(0, 10);

class ListeningHistory {
  ListeningHistory(this.db);
  final AuxDatabase db;

  Stream<List<ListeningDay>> watch(String userId, {DateTime? since}) {
    final query = db.select(db.listeningDays)
      ..where((r) => r.userId.equals(userId));
    if (since != null) {
      query.where((r) => r.day.isBiggerOrEqualValue(calendarDay(since)));
    }
    return query.watch();
  }

  Future<void> record(String user, String track, String title, String artist,
      String? art, DateTime start, Duration elapsed,
      {bool startedPlay = false}) async {
    if (elapsed == Duration.zero && !startedPlay) return;
    start = DateTime.fromMillisecondsSinceEpoch(start.millisecondsSinceEpoch);
    final end = start.add(elapsed);
    await db.transaction(() async {
      var cursor = start;
      do {
        final midnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
        final until = end.isBefore(midnight) ? end : midnight;
        final ms = until.difference(cursor).inMilliseconds;
        final plays = startedPlay && cursor == start ? 1 : 0;
        await db.into(db.listeningDays).insert(
              ListeningDay(
                  userId: user,
                  day: calendarDay(cursor),
                  trackId: track,
                  title: title,
                  artist: artist,
                  artwork: art,
                  plays: plays,
                  listenedMs: ms),
              onConflict: DoUpdate((old) => ListeningDaysCompanion.custom(
                    listenedMs: old.listenedMs + Constant(ms),
                    plays: old.plays + Constant(plays),
                  )),
            );
        cursor = until;
      } while (cursor.isBefore(end));
    });
  }
}
