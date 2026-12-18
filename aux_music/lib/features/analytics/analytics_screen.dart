import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/providers/listening_providers.dart';
import '../../core/theme/app_colors.dart';
import '../../data/local/database.dart';
import 'weekly_plays_chart.dart';

class ListeningRecap {
  ListeningRecap(List<ListeningDay> rows) {
    for (final row in rows) {
      total += row.listenedMs;
      if (row.plays == 0) continue;
      totalPlays += row.plays;
      songs.update(row.trackId, (v) => v + row.plays,
          ifAbsent: () => row.plays);
      details[row.trackId] = row;
      final credits = <String, String>{
        for (final name in row.artist.split(', '))
          if (name.trim().isNotEmpty) name.trim().toLowerCase(): name.trim()
      };
      if (credits.isEmpty) credits['unknown artist'] = 'Unknown artist';
      for (final entry in credits.entries) {
        final artist = entry.key;
        artists.update(artist, (v) => v + row.plays, ifAbsent: () => row.plays);
        artistNames[artist] = entry.value;
        if (row.plays > (artistHighlights[artist]?.plays ?? -1)) {
          artistHighlights[artist] = row;
        }
      }
      days.add(row.day);
    }
  }
  int total = 0;
  int totalPlays = 0;
  final artistNames = <String, String>{};
  final songs = <String, int>{};
  final artists = <String, int>{};
  final details = <String, ListeningDay>{};
  final days = <String>{};
  final artistHighlights = <String, ListeningDay>{};

  List<String> _rank(Map<String, int> counts) => counts.keys.toList()
    ..sort((a, b) {
      final byCount = counts[b]!.compareTo(counts[a]!);
      return byCount == 0 ? a.compareTo(b) : byCount;
    });

  late final rankedSongs = _rank(songs);
  late final topArtist = _rank(artists).first;
  late final artistTrack = artistHighlights[topArtist]!;
}

String _duration(int ms) {
  final duration = Duration(milliseconds: ms);
  if (duration.inHours > 0) {
    return '${duration.inHours}h ${duration.inMinutes % 60}m';
  }
  if (duration.inMinutes > 0) return '${duration.inMinutes} min';
  return '${duration.inSeconds} sec';
}

String _plays(int count) => '$count ${count == 1 ? 'play' : 'plays'}';

class AnalyticsScreen extends ConsumerStatefulWidget {
  const AnalyticsScreen({super.key});
  @override
  ConsumerState<AnalyticsScreen> createState() => _AnalyticsState();
}

class _AnalyticsState extends ConsumerState<AnalyticsScreen> {
  int period = 0;
  bool showArtist = true;

  @override
  Widget build(BuildContext context) {
    final history = ref.watch(listeningDaysProvider(period));
    return Scaffold(
      appBar: AppBar(title: const Text('Listening analytics')),
      body: SafeArea(
          child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
        children: [
          Wrap(spacing: 8, children: [
            for (final entry
                in const {7: '7 days', 30: '30 days', 0: 'All time'}.entries)
              ChoiceChip(
                  label: Text(entry.value),
                  selected: period == entry.key,
                  selectedColor: AuxColors.ember,
                  labelStyle: TextStyle(
                      color: period == entry.key
                          ? AuxColors.ink
                          : context.colors.paper),
                  showCheckmark: false,
                  onSelected: (_) => setState(() => period = entry.key)),
          ]),
          const SizedBox(height: 20),
          history.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, __) => TextButton(
                onPressed: () => ref.invalidate(listeningDaysProvider(period)),
                child:
                    const Text('Couldn’t load your listening history. Retry')),
            data: (rows) {
              if (rows.isEmpty) {
                return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 64),
                    child: Column(children: [
                      const Icon(Icons.graphic_eq,
                          size: 56, color: AuxColors.ember),
                      const SizedBox(height: 20),
                      Text('No listening time yet',
                          style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 8),
                      const Text(
                          'Play a song to start your recap for this period.',
                          textAlign: TextAlign.center),
                      if (period != 0) ...[
                        const SizedBox(height: 28),
                        const WeeklyPlaysChart(),
                      ],
                    ]));
              }
              final recap = ListeningRecap(rows);
              final first = recap.details[recap.rankedSongs.firstOrNull];
              final featured =
                  showArtist && first != null ? recap.artistTrack : first;
              final plays = first == null
                  ? 0
                  : showArtist
                      ? recap.artists[recap.topArtist]!
                      : recap.songs[first.trackId]!;
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                          color: AuxColors.ember,
                          borderRadius: BorderRadius.circular(24)),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Row(children: [
                              Icon(Icons.headphones_rounded,
                                  color: AuxColors.ink),
                              SizedBox(width: 8),
                              Expanded(
                                  child: Text('Total listening time',
                                      style: TextStyle(color: AuxColors.ink)))
                            ]),
                            const SizedBox(height: 24),
                            Text(_duration(recap.total),
                                style: const TextStyle(
                                    fontFamily: 'Fraunces',
                                    fontSize: 48,
                                    height: 1.05,
                                    color: AuxColors.ink)),
                            const SizedBox(height: 14),
                            Text(
                                '${_plays(recap.totalPlays)}  ·  ${recap.songs.length} songs  ·  ${recap.artists.length} artists  ·  ${recap.days.length} active days',
                                style: const TextStyle(color: AuxColors.ink)),
                          ]),
                    ),
                    const SizedBox(height: 24),
                    if (featured == null || first == null)
                      const Text(
                          'No plays counted in this period. Earlier versions saved listening time only.')
                    else ...[
                      Wrap(spacing: 8, children: [
                        for (final artist in [true, false])
                          ChoiceChip(
                              label: Text(
                                  artist ? 'Favorite artist' : 'Favorite song'),
                              selected: artist == showArtist,
                              onSelected: (_) =>
                                  setState(() => showArtist = artist)),
                      ]),
                      const SizedBox(height: 8),
                      ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child:
                              Stack(alignment: Alignment.bottomLeft, children: [
                            Positioned.fill(
                                child: ColoredBox(
                                    color: AuxColors.inkRaised,
                                    child: featured.artwork == null
                                        ? const Icon(Icons.album,
                                            size: 120, color: AuxColors.ember)
                                        : Image.network(featured.artwork!,
                                            fit: BoxFit.cover,
                                            errorBuilder: (_, __, ___) =>
                                                const Icon(Icons.album,
                                                    size: 120,
                                                    color: AuxColors.ember)))),
                            Container(
                                width: double.infinity,
                                constraints:
                                    const BoxConstraints(minHeight: 220),
                                alignment: Alignment.bottomLeft,
                                padding: const EdgeInsets.all(20),
                                decoration: const BoxDecoration(
                                    gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                      Colors.transparent,
                                      Colors.black87,
                                      Colors.black
                                    ])),
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                          showArtist
                                              ? recap
                                                  .artistNames[recap.topArtist]!
                                              : featured.title,
                                          style: const TextStyle(
                                              fontFamily: 'Fraunces',
                                              color: Colors.white,
                                              fontSize: 32)),
                                      Text(
                                          '${_plays(plays)}  ·  ${(100 * plays / recap.totalPlays).round()}% of plays',
                                          style: const TextStyle(
                                              color: AuxColors.emberSoft)),
                                    ])),
                          ])),
                      const SizedBox(height: 28),
                      const WeeklyPlaysChart(),
                      const SizedBox(height: 28),
                      Text('Top five songs',
                          style: Theme.of(context).textTheme.headlineSmall),
                      const Text('By play count'),
                      const SizedBox(height: 8),
                      for (final (index, id)
                          in recap.rankedSongs.take(5).indexed)
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(children: [
                              SizedBox(
                                  width: 34,
                                  child: Text('${index + 1}',
                                      style: const TextStyle(
                                          fontFamily: 'Fraunces',
                                          fontSize: 24,
                                          color: AuxColors.ember))),
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                    Text(recap.details[id]!.title,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.bold)),
                                    Text(
                                        '${recap.details[id]!.artist}  ·  ${_plays(recap.songs[id]!)}'),
                                    const SizedBox(height: 6),
                                    LinearProgressIndicator(
                                        value: recap.songs[id]! /
                                            recap.songs[first.trackId]!,
                                        color: AuxColors.ember,
                                        backgroundColor:
                                            context.colors.hairline),
                                  ])),
                            ])),
                    ],
                  ]);
            },
          ),
        ],
      )),
    );
  }
}
