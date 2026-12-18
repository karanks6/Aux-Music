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

final _podcastShelvesProvider = StreamProvider<List<_PodcastShelf>>((ref) async* {
  final repo = ref.watch(podcastRepositoryProvider);

  Future<List<Track>> preview(Podcast show) async {
    try {
      final episodes = await repo.fetchEpisodes(show, limit: 15);
      return [for (final ep in episodes) ep.toTrack(podcastTitle: show.title, podcastAuthor: show.author)];
    } catch (_) {
      // Keep other publishers available when a single feed is unreachable.
      return [];
    }
  }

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

  final previews = {for (final show in featuredPodcasts) show: preview(show)};
  final pending = <Future<_PodcastShelf>>[
    Future.wait(previews.entries.where((entry) => entry.key.title != 'The Joe Rogan Experience')
        .map((entry) async => (await entry.value).take(2)))
        .then((feeds) => _Episodes('Latest Episodes (Hindi)',
            (feeds.expand((feed) => feed).toList()..shuffle()).take(20).toList())),
    for (final entry in previews.entries.where((entry) => popularTitles.contains(entry.key.title)))
      entry.value.then((episodes) => _Episodes(entry.key.title, episodes)),
    for (final category in selectedCategories)
      repo.searchPodcasts(category['query']!).then((pods) =>
          _Shows(category['title']!, pods)),
    for (final category in selectedEpCategories)
      repo.searchPodcasts(category['query']!, limit: 6).then((shows) async {
        final episodes = await Future.wait(shows.map(preview));
        return _Episodes(category['title']!, [
          for (final feed in episodes) if (feed.isNotEmpty) feed.first,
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

    return Scaffold(
      body: RefreshIndicator(
        color: AuxColors.ember,
        backgroundColor: context.colors.inkRaised,
        onRefresh: () => ref.refresh(_podcastShelvesProvider.future),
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
                SizedBox(height: 200, child: _buildPodcastShelf(context, podcasts: featuredPodcasts)),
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
                    TextButton(onPressed: () => ref.invalidate(_podcastShelvesProvider), child: const Text('Retry')),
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
