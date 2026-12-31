import 'dart:io';

import 'package:aux_music/core/di/providers.dart';
import 'package:aux_music/core/providers/listening_providers.dart';
import 'package:aux_music/data/adapters/adapter_aggregator.dart';
import 'package:aux_music/data/models/track.dart';
import 'package:aux_music/features/home/home_rotation.dart';
import 'package:aux_music/features/home/home_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _titles = [
  'Bollywood Hits',
  'Global Hits',
  'Desi Hip-Hop',
  'Lofi',
  'English Hip-Hop',
  'Indie',
  'Trending Today',
  'Acoustic',
  'Punjabi Hits',
];

List<Track> _pool(String title, int count) => List.generate(
    count,
    (i) => Track(
        id: '$title-$i',
        title: '$title #$i',
        artistName: 'Artist $i',
        sourceId: 'youtube_music'));

class _Catalog extends Fake implements MusicAdapterAggregator {
  int requests = 0;
  int relatedRequests = 0;
  final rounds = <int>[];

  @override
  Future<List<Map<String, dynamic>>> getHomeRecommendations(
      {int round = 0}) async {
    rounds.add(round);
    requests++;
    return [
      for (final title in _titles)
        if (requests != 3 || title != 'Acoustic')
          {'title': title, 'tracks': _pool(title, 75)},
    ];
  }

  @override
  Future<List<Track>> relatedMusic(String id, String artist) async {
    relatedRequests++;
    return _pool('Made for you', 75);
  }
}

void main() {
  test('rotation uses the whole pool before repeating and handles short lists',
      () {
    for (final count in [0, 1, 2, 5, 20, 25, 32, 50, 75]) {
      final rotation = HomeRotation();
      final pool = _pool('Lofi', count);
      final candidates = [...pool, ...pool];
      final seen = <String>{};
      var previous = <Track>[];
      for (var round = 0; round < 5; round++) {
        final tracks = rotation.select('Lofi', candidates);
        expect(tracks, rotation.select('Lofi', candidates));
        expect(tracks.map((t) => t.id).toSet().length, count.clamp(0, 25));
        if (count > 1 && round > 0) {
          expect(tracks.first.id, isNot(previous.first.id));
        }
        for (final track in tracks) {
          if (seen.length < count) expect(seen.add(track.id), isTrue);
        }
        rotation.record({'Lofi': tracks});
        rotation.advance();
        previous = tracks;
      }
      expect(seen.length, count);
    }
  });

  test(
      'relaunch restores both prior rounds per account, even when rows load separately',
      () async {
    final root = await Directory.systemTemp.createTemp('aux-home-');
    addTearDown(() => root.delete(recursive: true));
    final titles = ['Made for you', ..._titles];
    for (var round = 0; round < 4; round++) {
      final rotation = await HomeRotation.load('user/a', root: root);
      expect(rotation.round, round);
      for (final title in titles) {
        final pool = _pool(title, 75);
        final tracks = rotation.select(title, pool);
        expect(tracks.first.id, '$title-${round % 3 * 25}');
        await rotation.record({title: tracks});
        expect(rotation.select(title, pool.reversed), tracks);
      }
      await rotation.record({'Made for you': []});
    }
    final other = await HomeRotation.load('other', root: root);
    expect(other.round, 0);
    expect(other.select('Lofi', _pool('Lofi', 75)).first.id, 'Lofi-0');
    final file = await root
        .list(recursive: true)
        .where((f) => f is File)
        .cast<File>()
        .single;
    await file.writeAsString('invalid');
    final recovered = await HomeRotation.load('user/a', root: root);
    expect(recovered.round, 0);
    expect(recovered.select('Lofi', _pool('Lofi', 75)), hasLength(25));
  });

  testWidgets('pulling Home twice changes all ten rows even with fixed sources',
      (tester) async {
    final catalog = _Catalog();
    final taste = MusicTaste([], [
      const Track(
          id: 'youtube_music:seed',
          title: 'Seed',
          artistName: 'Seed artist',
          sourceId: 'youtube_music'),
    ], DateTime.now());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 3200);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(overrides: [
      aggregatorProvider.overrideWithValue(catalog),
      homeRotationProvider.overrideWith((_) async => HomeRotation()),
      tasteProvider.overrideWithValue(taste),
    ], child: const MaterialApp(home: HomeScreen())));
    await tester.pumpAndSettle();

    for (var round = 0; round < 3; round++) {
      if (round > 0) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, 1300));
        await tester.pumpAndSettle();
      }
      expect(catalog.requests, round + 1);
      expect(catalog.relatedRequests, round + 1);
      for (final title in ['Made for you', ..._titles]) {
        expect(find.text('$title #${round * 25}'), findsOneWidget);
        if (round > 0) expect(find.text('$title #0'), findsNothing);
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Home restores the page and every playlist after replacing the route',
      (tester) async {
    final catalog = _Catalog();
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          pageBuilder: (_, state) =>
              NoTransitionPage(key: state.pageKey, child: const HomeScreen())),
      GoRoute(
          path: '/search',
          pageBuilder: (_, state) => NoTransitionPage(
              key: state.pageKey, child: const Text('Search'))),
    ]);
    addTearDown(router.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(overrides: [
      aggregatorProvider.overrideWithValue(catalog),
      homeRotationProvider.overrideWith((_) async => HomeRotation()),
      tasteProvider
          .overrideWithValue(MusicTaste([], _pool('seed', 1), DateTime.now())),
    ], child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();

    final vertical = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down);
    ScrollPosition page() => tester.state<ScrollableState>(vertical).position;
    ScrollPosition row(String title) {
      final section = find
          .ancestor(of: find.text(title), matching: find.byType(Column))
          .first;
      return tester
          .state<ScrollableState>(
              find.descendant(of: section, matching: find.byType(Scrollable)))
          .position;
    }

    Future<void> switchTabs() async {
      router.go('/search');
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsNothing);
      router.go('/');
      await tester.pumpAndSettle();
    }

    final offsets = <String, double>{};
    final titles = ['Made for you', ..._titles];
    for (final (i, title) in titles.indexed) {
      await tester.scrollUntilVisible(find.text(title), 220,
          scrollable: vertical);
      await tester.pumpAndSettle();
      offsets[title] = (i + 1) * 137.0;
      row(title).jumpTo(offsets[title]!);
      await tester.pumpAndSettle();
    }
    final bottom = page().pixels;
    expect(bottom, greaterThan(1000));
    await switchTabs();
    expect(page().pixels, bottom);
    for (final title in titles.reversed) {
      await tester.scrollUntilVisible(find.text(title), -220,
          scrollable: vertical);
      await tester.pumpAndSettle();
      expect(row(title).pixels, offsets[title], reason: title);
    }
    page().jumpTo(834.5);
    await tester.pumpAndSettle();
    await switchTabs();
    expect(page().pixels, 834.5);
    expect(row('Lofi').pixels, offsets['Lofi']);
    expect(catalog.rounds, [0]);
    page().jumpTo(0);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 550));
    await tester.pumpAndSettle();
    expect(catalog.rounds, [0, 1]);
    expect(row('Made for you').pixels, 0);
    expect(row('Bollywood Hits').pixels, 0);
  });

  testWidgets(
      'Home stays fixed through backgrounding, new likes, tabs and midnight',
      (tester) async {
    final catalog = _Catalog();
    final taste =
        StateProvider((_) => MusicTaste([], _pool('seed', 1), DateTime.now()));
    final rotation = HomeRotation();
    final homeVisible = ValueNotifier(true);
    addTearDown(homeVisible.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 3200);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          aggregatorProvider.overrideWithValue(catalog),
          homeRotationProvider.overrideWith((_) async => rotation),
          tasteProvider.overrideWith((ref) => ref.watch(taste)),
        ],
        child: MaterialApp(
            home: ValueListenableBuilder<bool>(
          valueListenable: homeVisible,
          builder: (_, visible, __) =>
              visible ? const HomeScreen() : const SizedBox(),
        ))));
    await tester.pumpAndSettle();
    final initial = {
      for (final title in ['Made for you', ..._titles])
        title: rotation.displayed(title)!.map((t) => t.id).toList()
    };
    void expectUnchanged() {
      expect(catalog.rounds, [0]);
      expect(catalog.relatedRequests, 1);
      for (final title in ['Made for you', ..._titles]) {
        expect(find.text('$title #0'), findsOneWidget);
        expect(rotation.displayed(title)!.map((t) => t.id), initial[title]);
      }
    }

    expectUnchanged();
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expectUnchanged();
    void reopen() {
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
    }

    reopen();
    await tester.pumpAndSettle();
    expectUnchanged();
    final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeScreen)),
        listen: false);
    container.read(taste.notifier).state =
        MusicTaste([], [_pool('Lofi', 50).last], DateTime.now());
    await tester.pumpAndSettle();
    expectUnchanged();
    await tester.pump(const Duration(hours: 25));
    await tester.pumpAndSettle();
    expectUnchanged();
    homeVisible.value = false;
    await tester.pumpAndSettle();
    homeVisible.value = true;
    await tester.pumpAndSettle();
    expectUnchanged();
    homeVisible.value = false;
    await tester.pumpAndSettle();
    reopen();
    homeVisible.value = true;
    await tester.pumpAndSettle();
    expectUnchanged();
    expect(tester.takeException(), isNull);
  });
}
