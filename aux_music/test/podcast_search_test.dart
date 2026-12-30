import 'dart:async';

import 'package:aux_music/core/providers/podcast_providers.dart';
import 'package:aux_music/data/local/database.dart';
import 'package:aux_music/data/models/podcast.dart';
import 'package:aux_music/data/repositories/podcast_repository.dart';
import 'package:aux_music/data/repositories/featured_podcasts.dart';
import 'package:aux_music/features/podcasts/podcast_search_screen.dart';
import 'package:aux_music/features/podcasts/podcasts_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _UnusedDatabase extends Fake implements AuxDatabase {}

class _DelayedDirectory extends Fake implements PodcastRepository {
  final slowShows = Completer<List<Podcast>>();
  @override
  Future<List<PodcastEpisode>> fetchEpisodes(Podcast podcast,
      {int? limit}) async {
    await slowShows.future;
    return [];
  }

  @override
  Future<List<Podcast>> searchPodcasts(String term, {int limit = 10}) async {
    if (limit != 10) return slowShows.future;
    return [
      Podcast(
          id: term,
          title: 'Available show',
          author: 'Host',
          description: '',
          feedUrl: 'https://example.invalid/feed')
    ];
  }
}

class _MixedDirectory extends Fake implements PodcastRepository {
  @override
  Future<List<Podcast>> searchPodcasts(String term, {int limit = 10}) async =>
      const [
        Podcast(
            id: 'directory',
            title: 'Show',
            author: 'Host',
            description: '',
            feedUrl: 'https://example.invalid/feed')
      ];

  @override
  Future<List<PodcastEpisode>> fetchEpisodes(Podcast podcast,
          {int? limit}) async =>
      podcast.id == 'directory'
          ? [
              const PodcastEpisode(
                  id: 'episode',
                  podcastId: 'directory',
                  title: 'Bottom shelf episode',
                  description: '',
                  streamUrl: 'https://example.invalid/one.mp3',
                  durationMs: 60000),
            ]
          : [];
}

class _DatedDirectory extends Fake implements PodcastRepository {
  final calls = <String, int>{};

  @override
  Future<List<Podcast>> searchPodcasts(String term, {int limit = 10}) async =>
      [];

  @override
  Future<List<PodcastEpisode>> fetchEpisodes(Podcast podcast,
      {int? limit}) async {
    calls.update(podcast.id, (n) => n + 1, ifAbsent: () => 1);
    PodcastEpisode episode(int? day) => PodcastEpisode(
          id: '${podcast.id}-$day',
          podcastId: podcast.id,
          title: 'Episode $day',
          description: '',
          durationMs: 1000,
          streamUrl: 'https://example.invalid/$day.mp3',
          publishedAt: day == null ? null : DateTime.utc(2025, 1, day),
        );
    return switch (featuredPodcasts.indexOf(podcast)) {
      0 => [episode(null), episode(1)],
      1 => [episode(2)],
      2 => [
          episode(1),
          episode(5),
          episode(1).copyWith(publishedAt: DateTime.utc(2999))
        ],
      3 => throw StateError('publisher unavailable'),
      _ => [episode(null)],
    };
  }
}

Map<String, dynamic> _episode(String title) => {
      'trackId': 123,
      'trackName': title,
      'collectionName': 'Science talk',
      'kind': 'podcast-episode',
      'episodeContentType': 'audio',
      'episodeUrl': 'https://example.invalid/episode.mp3',
    };

void main() {
  testWidgets(
      'featured covers are high resolution and newest releases lead both shelves',
      (tester) async {
    final repo = _DatedDirectory();
    await tester.pumpWidget(ProviderScope(overrides: [
      podcastRepositoryProvider.overrideWithValue(repo),
      subscribedPodcastsProvider.overrideWith((_) => Stream.value([])),
    ], child: const MaterialApp(home: PodcastsScreen())));
    await tester.pumpAndSettle();
    final shelf = find.byType(ListView).first;
    final titles = tester
        .widgetList<Text>(
            find.descendant(of: shelf, matching: find.byType(Text)))
        .map((t) => t.data)
        .toList();
    expect(titles.first, featuredPodcasts[2].title);
    expect(titles[2], featuredPodcasts[1].title);
    expect(titles[4], featuredPodcasts.first.title);
    expect(
        featuredPodcasts.every((p) => p.artworkUrl!.endsWith('/600x600bb.jpg')),
        isTrue);
    final latest = find.byType(ListView).at(1);
    expect(
        tester
            .widgetList<Text>(
                find.descendant(of: latest, matching: find.byType(Text)))
            .first
            .data,
        'Episode 5');
    expect(repo.calls.length, featuredPodcasts.length);
    expect(repo.calls.values, everyElement(1));
  });

  test('an old video backend falls back to podcast audio only', () async {
    final client = Dio();
    addTearDown(client.close);
    client.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      if (options.path.endsWith('/search/podcasts')) {
        handler.resolve(Response(requestOptions: options, data: {
          'data': [
            {'sourceId': 'youtube_music', 'title': 'Song'}
          ]
        }));
        return;
      }
      expect(options.queryParameters['media'], 'podcast');
      expect(options.queryParameters['entity'], 'podcastEpisode');
      handler.resolve(Response(requestOptions: options, data: {
        'results': [
          {..._episode('Song'), 'kind': 'song'},
          {..._episode('Music video'), 'episodeContentType': 'video'},
          {
            ..._episode('DJ mix'),
            'genres': [
              {'name': 'Music'}
            ]
          },
          {..._episode('No audio'), 'episodeUrl': ''},
          _episode('Interview'),
          _episode('Duplicate'),
        ],
      }));
    }));
    final repo = PodcastRepository(_UnusedDatabase(), client: client);
    final track = (await repo.searchEpisodes('science')).single;
    expect(track.title, 'Interview');
    expect(track.id, 'podcast:123');
    expect(track.sourceId, 'podcast');
    expect(track.streamUrl, 'https://example.invalid/episode.mp3');
  });

  testWidgets('the last episode shelf renders below the show shelves',
      (tester) async {
    await tester.pumpWidget(ProviderScope(overrides: [
      podcastRepositoryProvider.overrideWithValue(_MixedDirectory()),
      subscribedPodcastsProvider.overrideWith((_) => Stream.value([])),
    ], child: const MaterialApp(home: PodcastsScreen())));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1400));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Bottom shelf episode'), findsOneWidget);
  });

  testWidgets(
      'the first podcast shelf appears while other requests are pending',
      (tester) async {
    final directory = _DelayedDirectory();
    await tester.pumpWidget(ProviderScope(overrides: [
      podcastRepositoryProvider.overrideWithValue(directory),
      subscribedPodcastsProvider.overrideWith((_) => Stream.value([])),
    ], child: const MaterialApp(home: PodcastsScreen())));
    await tester.pumpAndSettle();
    expect(find.text('Featured podcasts'), findsOneWidget);
    expect(find.text('Available show'), findsWidgets);
    expect(find.byTooltip('Search podcasts'), findsOneWidget);
    directory.slowShows.complete([]);
    await tester.pumpAndSettle();
  });

  testWidgets('episode search shows the latest query and reuses recent results',
      (tester) async {
    final client = Dio();
    addTearDown(client.close);
    final pending = <String, Completer<void>>{};
    final requests = <String>[];
    client.interceptors
        .add(InterceptorsWrapper(onRequest: (options, handler) async {
      expect(options.path, endsWith('/search/podcasts'));
      final query = options.queryParameters['q'] as String;
      requests.add(query);
      await (pending[query] = Completer<void>()).future;
      handler.resolve(Response(requestOptions: options, data: {
        'results': [
          {..._episode('song'), 'kind': 'song'},
          _episode('$query episode'),
        ]
      }));
    }));

    await tester.pumpWidget(ProviderScope(overrides: [
      podcastRepositoryProvider.overrideWithValue(
          PodcastRepository(_UnusedDatabase(), client: client)),
    ], child: const MaterialApp(home: PodcastSearchScreen())));
    final input = find.byType(TextField);
    Future<void> enter(String term) async {
      await tester.enterText(input, term);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      // Dio schedules its interceptor on the event queue after the frame
      // that subscribes to the new query.
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
    }

    await tester.enterText(input, 's');
    await tester.pump();
    await enter('science');
    await enter('history');
    expect(requests, ['science', 'history']);
    pending['history']!.complete();
    await tester.pumpAndSettle();
    expect(find.text('history episode'), findsOneWidget);
    expect(find.text('song'), findsNothing);
    pending['science']!.complete();
    await tester.pumpAndSettle();
    expect(find.text('science episode'), findsNothing);
    await enter('SCIENCE');
    await tester.pumpAndSettle();
    expect(find.text('science episode'), findsOneWidget);
    expect(requests, ['science', 'history']);
  });
}
