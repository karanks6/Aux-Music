import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/router/app_router.dart';
import 'package:go_router/go_router.dart';
import '../../core/providers/podcast_providers.dart';
import '../../core/playback/playback_providers.dart';
import '../../data/models/track.dart';
import '../../data/models/podcast.dart';
import '../../data/repositories/featured_podcasts.dart';
import '../../data/repositories/podcast_repository.dart';

// ── Podcast Category Providers ──────────────────────────────────────────────

sealed class _PodcastShelf {
  const _PodcastShelf(this.title);
  final String title;
  bool get isEmpty;
}

class _Episodes extends _PodcastShelf {
  const _Episodes(super.title, this.tracks);
  final List<Track> tracks;
  @override
  bool get isEmpty => tracks.isEmpty;
}

class _Shows extends _PodcastShelf {
  const _Shows(super.title, this.podcasts);
  final List<Podcast> podcasts;
  @override
  bool get isEmpty => podcasts.isEmpty;
}

int _newestFirst(DateTime? a, DateTime? b) {
  if (a == null) return b == null ? 0 : 1;
  return b == null ? -1 : b.compareTo(a);
}

Future<List<PodcastEpisode>> _preview(PodcastRepository repo, Podcast show) async {
  try {
    final episodes = await repo.fetchEpisodes(show, limit: PodcastRepository.previewLimit);
    final now = DateTime.now();
    // Some feeds pin an old trailer or list scheduled releases first.
    return episodes.where((ep) => ep.publishedAt?.isAfter(now) != true).toList()
      ..sort((a, b) => _newestFirst(a.publishedAt, b.publishedAt));
  } catch (_) {
    return [];
  }
}

final _featuredPreviews = Provider.autoDispose((ref) {
  final repo = ref.watch(podcastRepositoryProvider);
  return {for (final show in featuredPodcasts) show: _preview(repo, show)};
});

// Reuse the shelf requests and keep undated or unreachable shows at the end.
final _rankedFeatured = StreamProvider.autoDispose<List<Podcast>>((ref) async* {
  final previews = ref.watch(_featuredPreviews);
  final releases = <Podcast, DateTime>{};
  final results = previews.entries.map((entry) async =>
      (entry.key, (await entry.value).firstOrNull?.publishedAt));
  await for (final (show, date) in Stream.fromFutures(results)) {
    if (date == null) continue;
    releases[show] = date;
    final ranked = featuredPodcasts.toList()..sort((a, b) {
      final byDate = _newestFirst(releases[a], releases[b]);
      return byDate != 0 ? byDate : featuredPodcasts.indexOf(a).compareTo(featuredPodcasts.indexOf(b));
    });
    yield ranked;
  }
  if (releases.isEmpty) yield featuredPodcasts;
});

final _podcastShelvesProvider = StreamProvider.autoDispose<List<_PodcastShelf>>((ref) async* {
  final repo = ref.watch(podcastRepositoryProvider);
  final previews = ref.watch(_featuredPreviews);
  Track track(PodcastEpisode ep, Podcast show) =>
      ep.toTrack(podcastTitle: show.title, podcastAuthor: show.author);

  final popularTitles = {
    'Prakhar Ke Pravachan', 'The Ranveer Show', 'Figuring Out with Raj Shamani',
    'WTF is with Nikhil Kamath', 'The Joe Rogan Experience',
  };
  // 3. Some Dynamic Podcast Album Shelves
  final categories = [
    {'title': 'Top Tech Podcasts', 'query': 'technology'},
    {'title': 'Comedy Specials', 'query': 'comedy'},
    {'title': 'News & Politics', 'query': 'news'},
    {'title': 'Science & History', 'query': 'science history'},
    {'title': 'True Crime', 'query': 'true crime'},
    {'title': 'Business & Finance', 'query': 'business'},
  ];
  categories.shuffle();
  final selectedCategories = categories.take(2).toList(); 
  
  // 4. More Single Episodes
  final epCategories = [
    {'title': 'Trending Tech Episodes', 'query': 'technology'},
    {'title': 'Popular Comedy Episodes', 'query': 'comedy'},
    {'title': 'New in Science', 'query': 'science'},
    {'title': 'Business Insights', 'query': 'startup business'},
  ];
  epCategories.shuffle();
  final selectedEpCategories = epCategories.take(1).toList(); 

  Future<_Episodes> latestHindi() async {
    final feeds = await Future.wait(previews.entries
        .where((entry) => entry.key.title != 'The Joe Rogan Experience')
        .map((entry) async => (await entry.value)
            .where((ep) => ep.publishedAt != null)
            .take(2)
            .map((ep) => (ep, entry.key))));
    final latest = feeds.expand((feed) => feed).toList()
      ..sort((a, b) => _newestFirst(a.$1.publishedAt, b.$1.publishedAt));
    return _Episodes('Latest Episodes (Hindi)', [
      for (final (ep, show) in latest.take(20)) track(ep, show),
    ]);
  }

  final pending = <Future<_PodcastShelf>>[
    latestHindi(),
    for (final entry in previews.entries.where((entry) => popularTitles.contains(entry.key.title)))
      entry.value.then((episodes) => _Episodes(entry.key.title, [
        for (final ep in episodes) track(ep, entry.key),
      ])),
    for (final category in selectedCategories)
      repo.searchPodcasts(category['query']!).then((pods) =>
          _Shows(category['title']!, pods)),
    for (final category in selectedEpCategories)
      repo.searchPodcasts(category['query']!, limit: 6).then((shows) async {
        final episodes = await Future.wait(shows.map((show) => _preview(repo, show)));
        return _Episodes(category['title']!, [
          for (final (i, feed) in episodes.indexed) if (feed.isNotEmpty) track(feed.first, shows[i]),
        ]);
      }),
  ];

  // Publish each completed shelf immediately, retaining its editorial position.
  final shelves = List<_PodcastShelf?>.filled(pending.length, null);
  final completions = pending.indexed.map((entry) async => (entry.$1, await entry.$2));
  var hasResults = false;
  await for (final (index, shelf) in Stream.fromFutures(completions)) {
    if (shelf.isEmpty) continue;
    hasResults = true;
    shelves[index] = shelf;
    yield shelves.whereType<_PodcastShelf>().toList();
  }
  if (!hasResults) yield [];

});

class PodcastsScreen extends ConsumerWidget {
  const PodcastsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subscriptions = ref.watch(subscribedPodcastsProvider);
    final shelvesAsync = ref.watch(_podcastShelvesProvider);
    final featured = ref.watch(_rankedFeatured).valueOrNull ?? featuredPodcasts;

    return Scaffold(
      body: RefreshIndicator(
        color: AuxColors.ember,
        backgroundColor: context.colors.inkRaised,
        onRefresh: () {
          ref.read(podcastRepositoryProvider).clearFeaturedPreviews(featuredPodcasts);
          ref.invalidate(_featuredPreviews);
          return ref.read(_podcastShelvesProvider.future);
        },
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AuxSpacing.lg, AuxSpacing.xl, AuxSpacing.lg, AuxSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Expanded(child: Text(
                        'Podcasts',
                        style: AuxTypography.display.copyWith(
                          color: context.colors.paper,
                          fontSize: 26,
                        ),
                      )),
                      IconButton(
                        tooltip: 'Search podcasts',
                        icon: const Icon(Icons.search_rounded),
                        onPressed: () => context.push(AppRoutes.podcastSearch),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Local RSS subscriptions
            _buildLocalSubscriptionsSection(context, subscriptions, ref),

            SliverToBoxAdapter(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(padding: const EdgeInsets.all(AuxSpacing.lg),
                    child: Text('Featured podcasts', style: AuxTypography.titleMd.copyWith(color: context.colors.paper))),
                SizedBox(height: 200, child: _buildPodcastShelf(context, podcasts: featured)),
              ],
            )),

            // Dynamic Shelves
            shelvesAsync.when(
              loading: () => SliverToBoxAdapter(
                child: Column(
                  children: List.generate(3, (index) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(AuxSpacing.lg),
                        child: Container(width: 150, height: 24, color: context.colors.inkRaised),
                      ),
                      SizedBox(height: 200, child: _buildShimmerShelf()),
                    ],
                  )),
                ),
              ),
              error: (e, _) => SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(AuxSpacing.xl),
                  child: Center(
                    child: Text('Failed to load podcasts.\n$e', style: AuxTypography.body.copyWith(color: context.colors.paperMuted), textAlign: TextAlign.center,),
                  ),
                ),
              ),
              data: (shelves) {
                if (shelves.isEmpty) {
                  return SliverToBoxAdapter(child: Column(children: [
                    const Text('Unable to load episode previews.'),
                    TextButton(onPressed: () => ref.invalidate(_featuredPreviews), child: const Text('Retry')),
                  ]));
                }
                return SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final shelf = shelves[index];
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              AuxSpacing.lg, AuxSpacing.xl, AuxSpacing.lg, AuxSpacing.md,
                            ),
                            child: Text(
                              shelf.title,
                              style: AuxTypography.titleMd.copyWith(color: context.colors.paper),
                            ),
                          ),
                          SizedBox(
                            height: 200,
                            child: switch (shelf) {
                              _Episodes(:final tracks) => _TrackShelf(tracks: tracks),
                              _Shows(:final podcasts) =>
                                _buildPodcastShelf(context, podcasts: podcasts),
                            },
                          ),
                        ],
                      );
                    },
                    childCount: shelves.length,
                  ),
                );
              },
            ),

            const SliverToBoxAdapter(child: SizedBox(height: AuxSpacing.xxxl)),
          ],
        ),
      ),
    );
  }



  Widget _buildLocalSubscriptionsSection(BuildContext context, AsyncValue subscriptions, WidgetRef ref) {
    return SliverToBoxAdapter(
      child: subscriptions.when(
        loading: () => const SizedBox(),
        error: (e, st) => const SizedBox(),
        data: (podcasts) {
          if (podcasts.isEmpty) return const SizedBox();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AuxSpacing.lg, AuxSpacing.xl, AuxSpacing.lg, AuxSpacing.md),
                child: Text('My Subscriptions', style: AuxTypography.titleMd.copyWith(color: context.colors.paper)),
              ),
              SizedBox(
                height: 200,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: AuxSpacing.lg),
                  itemCount: podcasts.length,
                  itemBuilder: (context, index) {
                    final pod = podcasts[index];
                    return GestureDetector(
                      onTap: () {
                        context.push(AppRoutes.podcastDetail.replaceFirst(':id', Uri.encodeComponent(pod.id)), extra: pod);
                      },
                      child: Container(
                        width: 160,
                        margin: const EdgeInsets.only(right: AuxSpacing.sm),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                          color: context.colors.inkRaised,
                        ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                              child: pod.artworkUrl != null
                                  ? Image.network(
                                      pod.artworkUrl!,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => const Center(
                                        child: Icon(Icons.podcasts_rounded, color: Colors.white54, size: 40),
                                      ),
                                    )
                                  : const Center(
                                      child: Icon(Icons.podcasts_rounded, color: Colors.white54, size: 40),
                                    ),
                            ),
                            Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.transparent,
                                    Colors.black.withValues(alpha: 0.1),
                                    Colors.black.withValues(alpha: 0.9),
                                  ],
                                  stops: const [0.0, 0.5, 1.0],
                                ),
                              ),
                              padding: const EdgeInsets.all(AuxSpacing.md),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  Text(
                                    pod.title,
                                    style: AuxTypography.bodySemiBold.copyWith(color: Colors.white),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    pod.author,
                                    style: AuxTypography.caption.copyWith(color: Colors.white70),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              top: AuxSpacing.xs,
                              right: AuxSpacing.xs,
                              child: IconButton(
                                icon: const Icon(Icons.delete_outline, color: Colors.white70),
                                onPressed: () {
                                  ref.read(podcastRepositoryProvider).unsubscribe(pod.id);
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildShimmerShelf() {
    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: AuxSpacing.lg),
      itemCount: 5,
      itemBuilder: (context, i) => Container(
        width: 160,
        height: 200,
        margin: const EdgeInsets.only(right: AuxSpacing.sm),
        decoration: BoxDecoration(
          color: context.colors.inkRaised,
          borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
        ),
      ),
    );
  }

  Widget _buildPodcastShelf(BuildContext context, {required List<Podcast> podcasts}) {
    if (podcasts.isEmpty) {
      return Center(
        child: Text(
          'Temporarily unavailable.',
          style: AuxTypography.body.copyWith(color: context.colors.paperMuted),
          textAlign: TextAlign.center,
        ),
      );
    }
    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: AuxSpacing.lg),
      itemCount: podcasts.length,
      itemBuilder: (context, index) {
        final pod = podcasts[index];
        return GestureDetector(
          onTap: () {
            context.push(AppRoutes.podcastDetail.replaceFirst(':id', Uri.encodeComponent(pod.id)), extra: pod);
          },
          child: Container(
            width: 160,
            margin: const EdgeInsets.only(right: AuxSpacing.sm),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
              color: context.colors.inkRaised,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                  child: pod.artworkUrl != null
                      ? Image.network(
                          pod.artworkUrl!,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const Center(
                            child: Icon(Icons.podcasts_rounded, color: Colors.white54, size: 40),
                          ),
                        )
                      : const Center(
                          child: Icon(Icons.podcasts_rounded, color: Colors.white54, size: 40),
                        ),
                ),
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.1),
                        Colors.black.withValues(alpha: 0.9),
                      ],
                      stops: const [0.0, 0.5, 1.0],
                    ),
                  ),
                  padding: const EdgeInsets.all(AuxSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        pod.title,
                        style: AuxTypography.bodySemiBold.copyWith(color: Colors.white),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        pod.author,
                        style: AuxTypography.caption.copyWith(color: Colors.white70),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

}

// ── Track Shelf ───────────────────────────────────────────────────────────

class _TrackShelf extends ConsumerWidget {
  const _TrackShelf({required this.tracks});
  final List<Track> tracks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (tracks.isEmpty) {
      return Center(
        child: Text(
          'Nothing here yet. Check back soon.',
          style: AuxTypography.body.copyWith(color: context.colors.paperMuted),
        ),
      );
    }

    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: AuxSpacing.lg),
      itemCount: tracks.length,
      itemBuilder: (context, index) {
        final track = tracks[index];
        return GestureDetector(
          onTap: () {
            final handler = ref.read(audioHandlerProvider);
            final currentItem = handler.mediaItem.value;
            final currentTrackId = currentItem?.extras?['trackId'] as String? ?? currentItem?.id;
            
            if (currentTrackId != track.id) {
              handler.playTracks(tracks, startIndex: index);
            }
            context.push(AppRoutes.nowPlaying);
          },
          child: Container(
            width: 160,
            margin: const EdgeInsets.only(right: AuxSpacing.sm),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
              color: context.colors.inkRaised,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Album Art
                ClipRRect(
                  borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                  child: track.artworkUrl != null
                      ? Image.network(
                          track.artworkUrl!,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) => const Center(
                            child: Icon(
                              Icons.podcasts_rounded,
                              color: Colors.white54,
                              size: 40,
                            ),
                          ),
                        )
                      : const Center(
                          child: Icon(
                            Icons.podcasts_rounded,
                            color: Colors.white54,
                            size: 40,
                          ),
                        ),
                ),
                // Gradient Overlay
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.1),
                        Colors.black.withValues(alpha: 0.9),
                      ],
                      stops: const [0.0, 0.5, 1.0],
                    ),
                  ),
                  padding: const EdgeInsets.all(AuxSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        track.title,
                        style: AuxTypography.bodySemiBold.copyWith(
                          color: Colors.white,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        track.artistName,
                        style: AuxTypography.caption.copyWith(
                          color: Colors.white70,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
