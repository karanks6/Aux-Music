import 'dart:async';

import 'package:aux_music/core/providers/podcast_providers.dart';
import 'package:aux_music/data/local/database.dart';
import 'package:aux_music/data/models/podcast.dart';
import 'package:aux_music/data/repositories/podcast_repository.dart';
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
  Future<List<PodcastEpisode>> fetchEpisodes(Podcast podcast, {int? limit}) async {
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

void main() {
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
        'data': [
          {
            'id': 'youtube_music:$query',
            'title': '$query episode',
            'artistName': 'QA',
            'sourceId': 'youtube_music'
          }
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
    pending['science']!.complete();
    await tester.pumpAndSettle();
    expect(find.text('science episode'), findsNothing);
    await enter('SCIENCE');
    await tester.pumpAndSettle();
    expect(find.text('science episode'), findsOneWidget);
    expect(requests, ['science', 'history']);
  });
}
