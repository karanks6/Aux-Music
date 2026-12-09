import 'dart:ffi';
import 'dart:io';

import 'package:aux_music/core/providers/listening_providers.dart';
import 'package:aux_music/data/local/database.dart';
import 'package:aux_music/data/models/track.dart';
import 'package:aux_music/data/repositories/listening_history.dart';
import 'package:aux_music/features/analytics/analytics_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/open.dart';

void main() {
  final now = DateTime(2026, 12, 8);
  const t1 = Track(
      id: 'youtube_music:a',
      title: 'Night',
      artistName: 'Luna',
      sourceId: 'youtube_music');
  const t2 = Track(
      id: 'youtube_music:b',
      title: 'Rise',
      artistName: 'Sol',
      sourceId: 'youtube_music');
  final day = ListeningDay(
      userId: 'u',
      day: calendarDay(now),
      trackId: t1.id,
      title: t1.title,
      artist: t1.artistName,
      listenedMs: 3600000);

  test(
      'listens and likes change candidate ranking, cold start keeps upstream order',
      () {
    expect(MusicTaste([], [], now).rank([t2, t1, t2]), [t2, t1]);
    final taste = MusicTaste([day], [t1], now);
    expect(taste.discoverySeeds.single.id, t1.id);
    expect(taste.rank([t2, t1]).first, t1);
  });

  test('discovery uses distinct favorite artists and merges overlapping results', () {
    final anotherLuna = t1.copyWith(id: 'youtube_music:c', title: 'Moon');
    final other = t2.copyWith(id: 'jiosaavn:d', artistName: 'Nova');
    final taste = MusicTaste([day], [anotherLuna, t2, other], now);
    expect(taste.discoverySeeds.map((s) => s.id).toSet(), {t1.id, t2.id, other.id});
    final discovery = t2.copyWith(id: 'youtube_music:e', artistName: 'Aura');
    expect(taste.discoveryMix([
      [t1, anotherLuna], [], [discovery, anotherLuna]
    ], {t1.id}).map((t) => t.id), unorderedEquals([anotherLuna.id, discovery.id]));
  });

  test('daily counters accumulate, split at midnight and stay account scoped',
      () async {
    if (Platform.isWindows) {
      open.overrideFor(
          OperatingSystem.windows, () => DynamicLibrary.open('winsqlite3.dll'));
    }
    final db = AuxDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final history = ListeningHistory(db);
    Future<void> record(String uid, DateTime start, int ms) => history.record(
        uid,
        t1.id,
        t1.title,
        t1.artistName,
        null,
        start,
        Duration(milliseconds: ms));
    await record('u', now.subtract(const Duration(seconds: 1)), 3000);
    await Future.wait([
      record('u', now, 500),
      record('u', now, 500),
      record('other', now, 5000)
    ]);
    final rows = await history.watch('u').first;
    expect(rows, hasLength(2));
    expect(ListeningRecap(rows).total, 4000);
    expect(
        (await history.watch('u', since: now).first).single.listenedMs, 3000);
  });

  testWidgets('recap switches favorites and period, handles empty history',
      (tester) async {
    await tester.pumpWidget(ProviderScope(overrides: [
      listeningDaysProvider(0).overrideWith((ref) => Stream.value([day])),
      listeningDaysProvider(7).overrideWith((ref) => Stream.value([])),
    ], child: const MaterialApp(home: AnalyticsScreen())));
    await tester.pumpAndSettle();
    expect(find.text('1h 0m'), findsOneWidget);
    expect(find.text('Luna'), findsOneWidget);
    await tester.tap(find.text('Favorite song'));
    await tester.pumpAndSettle();
    expect(find.text('Luna'), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -430));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wed'));
    await tester.pumpAndSettle();
    expect(find.text('Wednesday  ·  0 sec'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.tap(find.text('7 days'));
    await tester.pumpAndSettle();
    expect(find.text('No listening time yet'), findsOneWidget);
  });
}
