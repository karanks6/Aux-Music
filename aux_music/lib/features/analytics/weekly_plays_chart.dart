import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/listening_providers.dart';
import '../../core/theme/app_colors.dart';
import '../../data/local/database.dart';
import '../../data/repositories/listening_history.dart';

Map<String, int> playsByDate(Iterable<ListeningDay> rows) {
  final counts = <String, int>{};
  for (final row in rows) {
    if (row.plays > 0) {
      counts[row.day] = (counts[row.day] ?? 0) + row.plays;
    }
  }
  return counts;
}

final _dailyPlays = Provider.autoDispose((ref) {
  // A rolling recap period can cut a calendar week in half.
  return ref.watch(listeningDaysProvider(0)).whenData(playsByDate);
});

final _today = Provider.autoDispose((ref) {
  final now = DateTime.now();
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  final timer = Timer(tomorrow.difference(now), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  return DateUtils.dateOnly(now);
});

DateTime _monday(DateTime date) =>
    DateUtils.addDaysToDate(date, DateTime.monday - date.weekday);

class WeeklyPlaysChart extends ConsumerStatefulWidget {
  const WeeklyPlaysChart({super.key});

  @override
  ConsumerState<WeeklyPlaysChart> createState() => _WeeklyPlaysChartState();
}

class _WeeklyPlaysChartState extends ConsumerState<WeeklyPlaysChart> {
  static const names = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  static const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  DateTime? _selectedDate;
  double _dragDistance = 0;

  String _date(DateTime day) => '${day.day} ${months[day.month - 1]}';
  String _plays(int count) => '$count ${count == 1 ? 'play' : 'plays'}';

  String _comparison(int total, int? previous) {
    if (previous == null) return 'First recorded week';
    final change = total - previous;
    if (change == 0) return 'Same as previous week';
    final direction = change > 0 ? 'more' : 'fewer';
    final count = change.abs();
    final unit = count == 1 ? 'play' : 'plays';
    var percent = '';
    if (previous > 0) {
      final magnitude = count * 100 / previous;
      final rounded = magnitude < 1 ? '<1' : magnitude.round().toString();
      percent = ' ($rounded%)';
    }
    return '$count $direction $unit$percent vs previous week';
  }

  @override
  Widget build(BuildContext context) {
    final today = ref.watch(_today);
    return ref.watch(_dailyPlays).when(
          loading: () => const LinearProgressIndicator(),
          error: (_, __) => TextButton(
            onPressed: () => ref.invalidate(listeningDaysProvider(0)),
            child: const Text('Retry loading daily plays'),
          ),
          data: (counts) {
            if (counts.isEmpty) return const SizedBox.shrink();
            final earliest =
                counts.keys.reduce((a, b) => a.compareTo(b) < 0 ? a : b);
            final firstWeek = _monday(DateTime.parse(earliest));
            final currentWeek = _monday(today);
            final selected = _selectedDate ?? today;
            final start = _monday(selected);
            final dates =
                List.generate(7, (i) => DateUtils.addDaysToDate(start, i));
            final end = dates.last;
            final values = [
              for (final date in dates) counts[calendarDay(date)] ?? 0
            ];
            final peak = values.fold(1, (max, n) => n > max ? n : max);
            final total = values.reduce((a, b) => a + b);
            final previous = start.isAfter(firstWeek)
                ? dates.fold<int>(0, (sum, date) {
                    final prior = DateUtils.addDaysToDate(date, -7);
                    return sum + (counts[calendarDay(prior)] ?? 0);
                  })
                : null;
            final index = selected.weekday - 1;
            final firstYear = start.year == end.year ? '' : ' ${start.year}';
            final range =
                '${_date(start)}$firstYear – ${_date(end)} ${end.year}';
            final text = Theme.of(context).textTheme;

            void changeWeek(int offset) {
              final next = DateUtils.addDaysToDate(selected, offset * 7);
              setState(() =>
                  _selectedDate = _monday(next) == currentWeek ? null : next);
            }

            final goBack = previous == null ? null : () => changeWeek(-1);
            final goForward =
                start.isBefore(currentWeek) ? () => changeWeek(1) : null;

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (_) => _dragDistance = 0,
              onHorizontalDragUpdate: (drag) => _dragDistance += drag.delta.dx,
              onHorizontalDragEnd: (drag) {
                final velocity = drag.primaryVelocity ?? 0;
                if (_dragDistance.abs() < 40 && velocity.abs() < 350) return;
                final motion = velocity.abs() >= 350 ? velocity : _dragDistance;
                (motion > 0 ? goBack : goForward)?.call();
              },
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Plays by weekday', style: text.headlineSmall),
                    const SizedBox(height: 10),
                    Text('Week total  ·  ${_plays(total)}',
                        style: text.titleMedium),
                    const SizedBox(height: 4),
                    Row(children: [
                      if (previous != null) ...[
                        Icon(
                          total == previous
                              ? Icons.trending_flat_rounded
                              : total > previous
                                  ? Icons.trending_up_rounded
                                  : Icons.trending_down_rounded,
                          size: 18,
                          color: AuxColors.ember,
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                          child: Text(_comparison(total, previous),
                              style: text.bodySmall?.copyWith(
                                  color: context.colors.paperMuted))),
                    ]),
                    const SizedBox(height: 12),
                    Text(
                        '${names[index]}, ${_date(selected)}  ·  ${_plays(values[index])}',
                        style: text.titleMedium),
                    const SizedBox(height: 16),
                    Row(children: [
                      for (final (i, date) in dates.indexed)
                        Expanded(
                            child: Semantics(
                          button: true,
                          selected: i == index,
                          label:
                              '${names[i]}, ${_date(date)} ${date.year}, ${_plays(values[i])}',
                          child: InkWell(
                            onTap: () => setState(() =>
                                _selectedDate = date == today ? null : date),
                            borderRadius: BorderRadius.circular(10),
                            child: ExcludeSemantics(
                                child: Column(children: [
                              Text('${values[i]}',
                                  style: text.labelMedium?.copyWith(
                                      color: i == index
                                          ? AuxColors.ember
                                          : context.colors.paperMuted)),
                              const SizedBox(height: 6),
                              SizedBox(
                                  height: 80,
                                  child: Align(
                                    alignment: Alignment.bottomCenter,
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 180),
                                      width: 20,
                                      height: 2 + 78 * values[i] / peak,
                                      decoration: BoxDecoration(
                                        color: AuxColors.ember.withValues(
                                            alpha: i == index ? 1 : .5),
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                    ),
                                  )),
                              const SizedBox(height: 6),
                              Text(names[i].substring(0, 3),
                                  style: text.labelSmall?.copyWith(
                                    color: i == index
                                        ? AuxColors.ember
                                        : context.colors.paperMuted,
                                    fontWeight: i == index
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                  )),
                            ])),
                          ),
                        )),
                    ]),
                    const SizedBox(height: 6),
                    Row(children: [
                      IconButton(
                        tooltip: 'Previous week',
                        onPressed: goBack,
                        icon: const Icon(Icons.chevron_left_rounded),
                      ),
                      Expanded(
                          child: Text(range,
                              textAlign: TextAlign.center,
                              style: text.titleSmall)),
                      IconButton(
                        tooltip: 'Next week',
                        onPressed: goForward,
                        icon: const Icon(Icons.chevron_right_rounded),
                      ),
                    ]),
                  ]),
            );
          },
        );
  }
}
