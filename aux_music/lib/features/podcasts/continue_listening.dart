import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/playback/playback_providers.dart';
import '../../core/providers/podcast_providers.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../services/playback_resume.dart';

class ContinueListening extends ConsumerWidget {
  const ContinueListening({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final episodes = ref.watch(unfinishedEpisodesProvider);
    if (episodes.isEmpty) return const SizedBox.shrink();

    void resume(EpisodeProgress episode) {
      ref.read(audioHandlerProvider).playTrack(episode.track);
      context.push(AppRoutes.nowPlaying);
    }

    final scale = MediaQuery.textScalerOf(context);
    final height = 42 +
        math.max(72.0, scale.scale(15) * 3 + scale.scale(12) * 1.4 + 4) +
        scale.scale(12) * 1.4;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              AuxSpacing.lg, 0, AuxSpacing.sm, AuxSpacing.sm),
          child: Row(children: [
            Expanded(
                child: Text('Continue listening',
                    style: AuxTypography.titleMd
                        .copyWith(color: context.colors.paper))),
            if (episodes.length > 1)
              TextButton(
                onPressed: () => _showAll(context, resume),
                style: TextButton.styleFrom(foregroundColor: AuxColors.ember),
                child: const Text('See all'),
              )
            else
              const SizedBox(height: AuxSpacing.minTapTarget),
          ]),
        ),
        SizedBox(
          height: height,
          child: LayoutBuilder(builder: (context, constraints) {
            final width = episodes.length == 1
                ? constraints.maxWidth - 2 * AuxSpacing.lg
                : math.min(356.0, constraints.maxWidth - 58);
            return ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: AuxSpacing.lg),
              itemCount: episodes.length,
              separatorBuilder: (_, __) => const SizedBox(width: AuxSpacing.md),
              itemBuilder: (_, index) => SizedBox(
                width: width,
                child: _EpisodeCard(episode: episodes[index], onResume: resume),
              ),
            );
          }),
        ),
      ],
    );
  }

  void _showAll(BuildContext context, ValueChanged<EpisodeProgress> resume) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      useRootNavigator: true,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: context.colors.ink,
      builder: (sheet) => Consumer(builder: (context, ref, _) {
        final episodes = ref.watch(unfinishedEpisodesProvider);
        return ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .75),
          child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Continue listening',
                      style: AuxTypography.titleMd
                          .copyWith(color: context.colors.paper)),
                  if (episodes.isEmpty)
                    const Padding(
                        padding: EdgeInsets.all(AuxSpacing.xl),
                        child: Text('All caught up'))
                  else
                    Flexible(
                        child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.all(AuxSpacing.lg),
                      itemCount: episodes.length,
                      separatorBuilder: (_, __) =>
                          const SizedBox(height: AuxSpacing.md),
                      itemBuilder: (_, index) => _EpisodeCard(
                        episode: episodes[index],
                        onResume: (episode) {
                          Navigator.pop(sheet);
                          resume(episode);
                        },
                      ),
                    )),
                ],
              )),
        );
      }),
    );
  }
}

class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({required this.episode, required this.onResume});
  final EpisodeProgress episode;
  final ValueChanged<EpisodeProgress> onResume;

  String get _timeLabel {
    final left = episode.remaining;
    final duration = left ?? episode.position;
    final suffix = left == null ? 'played' : 'left';
    if (duration.inMinutes == 0) {
      return '${(duration.inMilliseconds / 1000).ceil()} sec $suffix';
    }
    final minutes = left == null
        ? duration.inMinutes
        : (duration.inMilliseconds / 60000).ceil();
    final hours = minutes ~/ 60;
    return [
      if (hours > 0) '$hours hr',
      if (minutes % 60 > 0) '${minutes % 60} min',
      suffix,
    ].join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final track = episode.track;
    final progress = track.durationMs > 0
        ? (episode.position.inMilliseconds / track.durationMs).clamp(0.0, 1.0)
        : null;
    final colors = context.colors;
    final artwork = track.artworkUrl;
    final fallback = ColoredBox(
        color: colors.hairline,
        child: const Icon(Icons.podcasts_rounded,
            size: 34, color: AuxColors.ember));
    return Semantics(
      button: true,
      label: 'Resume ${track.title}, ${track.artistName}, $_timeLabel',
      excludeSemantics: true,
      onTap: () => onResume(episode),
      child: Material(
        color: colors.inkRaised,
        borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onResume(episode),
          child: Padding(
            padding: const EdgeInsets.all(AuxSpacing.md),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(AuxSpacing.sm),
                      child: SizedBox.square(
                        dimension: 72,
                        child: artwork == null || artwork.isEmpty
                            ? fallback
                            : Image.network(
                                artwork,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => fallback,
                              ),
                      ),
                    ),
                    const SizedBox(width: AuxSpacing.md),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(track.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AuxTypography.bodySemiBold
                                  .copyWith(color: colors.paper)),
                          const SizedBox(height: AuxSpacing.xs),
                          Text(track.artistName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AuxTypography.caption
                                  .copyWith(color: colors.paperMuted)),
                        ])),
                    const SizedBox(width: AuxSpacing.sm),
                    const CircleAvatar(
                        radius: 18,
                        backgroundColor: AuxColors.ember,
                        child: Icon(Icons.play_arrow_rounded,
                            color: AuxColors.ink)),
                  ]),
                  const SizedBox(height: AuxSpacing.md),
                  Row(children: [
                    if (progress != null) ...[
                      Expanded(
                          child: LinearProgressIndicator(
                        value: progress,
                        color: AuxColors.ember,
                        backgroundColor: colors.hairline,
                        minHeight: 5,
                        borderRadius: BorderRadius.circular(4),
                      )),
                      const SizedBox(width: AuxSpacing.md),
                    ],
                    ConstrainedBox(
                      constraints: BoxConstraints(
                          maxWidth: MediaQuery.sizeOf(context).width * .48),
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(_timeLabel,
                              style: AuxTypography.tabularDuration
                                  .copyWith(color: colors.paper))),
                    ),
                  ]),
                ]),
          ),
        ),
      ),
    );
  }
}
