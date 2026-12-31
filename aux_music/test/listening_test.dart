import 'dart:ffi';
import 'dart:io';

import 'package:aux_music/core/providers/listening_providers.dart';
import 'package:aux_music/data/local/database.dart';
import 'package:aux_music/data/models/track.dart';
import 'package:aux_music/data/repositories/listening_history.dart';
import 'package:aux_music/features/analytics/analytics_screen.dart';
import 'package:aux_music/features/analytics/weekly_plays_chart.dart';
import 'package:aux_music/services/listening_meter.dart';
import 'package:audio_service/audio_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/open.dart';

void main() {
  setUpAll(() {
    if (Platform.isWindows) {
      open.overrideFor(
          OperatingSystem.windows, () => DynamicLibrary.open('winsqlite3.dll'));
    }
  });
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
      plays: 1,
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

  test('genre shelves balance preferred artists, collaborators and discovery', () {
    final pool = List.generate(32, (i) => t1.copyWith(
      id: 'youtube_music:genre$i',
      artistName: i < 24 ? 'New artist $i' : 'Guest $i, Luna',
    ));
    final taste = MusicTaste([], [t1], now);
    for (final title in ['Bollywood Hits', 'Desi Hip-Hop', 'Lofi',
      'English Hip-Hop', 'Indie', 'Acoustic', 'Punjabi Hits']) {
      final ranked = taste.rankShelf(title, [...pool, pool.first]);
      expect(ranked.map((t) => t.id).toSet().length, 25);
      expect(ranked.take(3).any((t) => t.artistName.contains('Luna')), isTrue);
      expect(ranked[3].artistName, startsWith('New artist'));
      expect(MusicTaste([], [], now).rankShelf(title, pool), pool.take(25).toList());
    }
  });

  test('chart shelves personalize within the source top five at each depth', () {
    final pool = List.generate(15, (i) => t2.copyWith(
      id: 'youtube_music:chart$i', artistName: i % 5 == 4 ? 'Luna' : 'Artist $i',
    ));
    for (final title in ['Global Hits', 'Trending Today']) {
      final ranked = MusicTaste([], [t1], now).rankShelf(title, pool);
      expect(ranked.first, pool[4]);
      for (int i = 0; i < pool.length; i += 5) {
        expect(ranked.skip(i).take(5), unorderedEquals(pool.skip(i).take(5)));
      }
    }
  });

  test('daily counters accumulate, split at midnight and stay account scoped',
      () async {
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
        Duration(milliseconds: ms), startedPlay: true);
    await record('u', now.subtract(const Duration(seconds: 1)), 3000);
    await Future.wait([
      record('u', now, 500),
      record('u', now, 500),
      record('other', now, 5000)
    ]);
    final rows = await history.watch('u').first;
    expect(rows, hasLength(2));
    expect(ListeningRecap(rows).total, 4000);
    expect(ListeningRecap(rows).totalPlays, 3);
    expect((await history.watch('u', since: now).first).single.plays, 2);
    expect(
        (await history.watch('u', since: now).first).single.listenedMs, 3000);
  });

  test('rankings and weekday totals count starts regardless of song length', () {
    final short = day.copyWith(trackId: 'short', title: 'Short', artist: 'Sol, Echo', plays: 3, listenedMs: 2000);
    final another = day.copyWith(trackId: 'another', artist: 'Sol', plays: 2, listenedMs: 3000);
    final legacy = day.copyWith(trackId: 'legacy', plays: 0, listenedMs: 9000000);
    final recap = ListeningRecap([day, short, another, legacy]);
    expect(recap.rankedSongs, ['short', 'another', day.trackId]);
    expect(recap.topArtist, 'sol');
    expect(recap.artists['sol'], 5);
    expect(recap.artists['echo'], 3);
    expect(playsByDate([day, short, another, legacy])[calendarDay(now)], 6);
    expect(recap.totalPlays, 6);
    expect(recap.total, 12605000);
  });

  test('restoring and continuing a song does not count a new play', () async {
    final db = AuxDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final history = ListeningHistory(db);
    const item = MediaItem(id: 'a', title: 'Song');
    final before = ListeningMeter(history)..update('u', item);
    await before.close();
    final after = ListeningMeter(history);
    after.update('u', item, active: false);
    after.update('u', item, continuing: true);
    after.update('u', item, active: false);
    after.update('u', item);
    after.update('u', item, replay: true);
    await after.close();
    expect(ListeningRecap(await history.watch('u').first).totalPlays, 2);
  });

  test('count starts and replays once, across pauses and checkpoints', () async {
    final db = AuxDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final history = ListeningHistory(db);
    final meter = ListeningMeter(history);
    const song = MediaItem(id: 'a', title: 'Song');
    final entry = Object();
    void update({bool active = true, bool replay = false}) =>
        meter.update('u', song, source: entry, active: active, replay: replay);
    update(active: false);
    update();
    update();
    meter.flush();
    update(active: false);
    update();
    update(replay: true);
    meter.update('u', song, source: Object());
    meter.update('u', const MediaItem(id: 'podcast:b', title: 'Episode'));
    await meter.close();
    expect((await history.watch('u').first).single.plays, 3);
  });

  test('v3 migration preserves duration and starts counting at zero', () async {
    final db = AuxDatabase.forTesting(NativeDatabase.memory(setup: (raw) {
      raw.execute('CREATE TABLE listening_days (user_id TEXT, day TEXT, track_id TEXT, title TEXT, artist TEXT, artwork TEXT, listened_ms INTEGER, PRIMARY KEY(user_id, day, track_id))');
      raw.execute("INSERT INTO listening_days VALUES ('u', '2026-12-08', 'a', 'Song', 'Artist', NULL, 120000)");
      raw.execute('PRAGMA user_version = 3');
      raw.execute('CREATE TABLE playlists (id INTEGER PRIMARY KEY)');
      raw.execute('CREATE TABLE playlist_tracks (playlist_id INTEGER)');
      raw.execute('INSERT INTO playlists VALUES (1)');
      raw.execute('INSERT INTO playlist_tracks VALUES (1), (2)');
    }));
    addTearDown(db.close);
    final history = ListeningHistory(db);
    final old = ListeningRecap(await history.watch('u').first);
    expect(old.total, 120000);
    final memberships = await db.customSelect('SELECT playlist_id FROM playlist_tracks').get();
    expect(memberships.map((row) => row.read<int>('playlist_id')), [1]);
    expect(old.rankedSongs, isEmpty);
    await history.record('u', 'a', 'Song', 'Artist', null, now, Duration.zero, startedPlay: true);
    final current = (await history.watch('u').first).single;
    expect(current.listenedMs, 120000);
    expect(current.plays, 1);
  });

  testWidgets('each week has independent daily counts, including empty weeks',
      (tester) async {
    final today = DateTime.now();
    String friday(int weeksAgo) => calendarDay(DateTime(today.year, today.month,
        today.day - today.weekday + DateTime.friday - weeksAgo * 7));
    await tester.pumpWidget(ProviderScope(overrides: [
      listeningDaysProvider(0).overrideWith((ref) => Stream.value([
        day.copyWith(day: friday(1), plays: 4),
        day.copyWith(day: friday(1), trackId: 'two', plays: 2),
        day.copyWith(day: friday(2), plays: 3),
        day.copyWith(day: friday(4), plays: 8),
      ])),
    ], child: const MaterialApp(home: Scaffold(body: WeeklyPlaysChart()))));
    await tester.pumpAndSettle();
    expect(find.text('Week total  ·  0 plays'), findsOneWidget);
    expect(find.text('6 fewer plays (100%) vs previous week'), findsOneWidget);
    IconButton weekButton(String label) => tester.widget<IconButton>(
        find.byWidgetPredicate((w) => w is IconButton && w.tooltip == label));
    expect(weekButton('Next week').onPressed, isNull);
    Future<void> navigate(String label, int expected) async {
      await tester.tap(find.byTooltip(label));
      await tester.pumpAndSettle();
      expect(find.text('Week total  ·  $expected plays'), findsOneWidget);
    }
    await navigate('Previous week', 6);
    expect(find.text('3 more plays (100%) vs previous week'), findsOneWidget);
    await tester.tap(find.text('Fri'));
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp(r'^Friday, .*6 plays$')), findsOneWidget);
    await navigate('Previous week', 3);
    expect(find.text('3 more plays vs previous week'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Friday, .*3 plays$')), findsOneWidget);
    await navigate('Previous week', 0);
    await navigate('Previous week', 8);
    expect(find.text('First recorded week'), findsOneWidget);
    expect(weekButton('Previous week').onPressed, isNull);
    await navigate('Next week', 0);
    await navigate('Next week', 3);
    await navigate('Next week', 6);
    await navigate('Next week', 0);
  });

  testWidgets('swipes change one week within bounds and update the comparison',
      (tester) async {
    final today = DateTime.now();
    String monday(int weeksAgo) => calendarDay(DateTime(today.year, today.month,
        today.day - today.weekday + 1 - weeksAgo * 7));
    await tester.pumpWidget(ProviderScope(overrides: [
      listeningDaysProvider(0).overrideWith((ref) => Stream.value([
        day.copyWith(day: monday(0), plays: 38),
        day.copyWith(day: monday(1), plays: 29),
        day.copyWith(day: monday(2), plays: 30),
        day.copyWith(day: monday(3), plays: 30),
      ])),
    ], child: const MaterialApp(home: Scaffold(body: WeeklyPlaysChart()))));
    await tester.pumpAndSettle();

    final label = find.text('Wed');
    final total = find.text('Week total  ·  38 plays');
    expect(tester.getBottomLeft(total).dy, lessThan(tester.getTopLeft(label).dy));
    expect(tester.getTopLeft(find.byTooltip('Previous week')).dy,
        greaterThan(tester.getBottomLeft(label).dy));
    expect(find.text('9 more plays (31%) vs previous week'), findsOneWidget);
    Future<void> swipe(double dx, int expected) async {
      await tester.drag(label, Offset(dx, 0));
      await tester.pumpAndSettle();
      expect(find.text('Week total  ·  $expected plays'), findsOneWidget);
    }

    await swipe(-140, 38);
    await swipe(140, 29);
    expect(find.text('1 fewer play (3%) vs previous week'), findsOneWidget);
    await swipe(140, 30);
    expect(find.text('Same as previous week'), findsOneWidget);
    await swipe(140, 30);
    await swipe(140, 30);
    expect(find.text('First recorded week'), findsOneWidget);
    await swipe(-140, 30);
    await swipe(-140, 29);
    await swipe(-140, 38);
    expect(find.text('9 more plays (31%) vs previous week'), findsOneWidget);
  });

  testWidgets('recap switches favorites and period, handles empty history',
      (tester) async {
    const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final today = DateTime.now();
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final todayName = weekdays[today.weekday - 1];
    final yesterdayName = weekdays[yesterday.weekday - 1];
    await tester.pumpWidget(ProviderScope(overrides: [
      listeningDaysProvider(0).overrideWith((ref) =>
          Stream.value([day.copyWith(day: calendarDay(yesterday))])),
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
    Text weekdayLabel(String name) =>
        tester.widget<Text>(find.text(name.substring(0, 3)));
    expect(find.textContaining(RegExp('^$todayName, .*0 plays')), findsOneWidget);
    expect(weekdayLabel(todayName).style!.fontWeight, FontWeight.bold);
    expect(weekdayLabel(yesterdayName).style!.fontWeight, FontWeight.normal);
    if (today.weekday == DateTime.monday) {
      await tester.ensureVisible(find.byTooltip('Previous week'));
      await tester.tap(find.byTooltip('Previous week'));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(find.text(yesterdayName.substring(0, 3)));
    await tester.tap(find.text(yesterdayName.substring(0, 3)));
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp('^$yesterdayName, .*1 play')), findsOneWidget);
    expect(weekdayLabel(yesterdayName).style!.fontWeight, FontWeight.bold);
    expect(weekdayLabel(todayName).style!.fontWeight, FontWeight.normal);
    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.tap(find.text('7 days'));
    await tester.pumpAndSettle();
    expect(find.text('No listening time yet'), findsOneWidget);
  });
}
