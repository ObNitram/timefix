import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/date_utils.dart';
import '../../../domain/models.dart';
import '../../../state/clock.dart';
import '../../../state/providers.dart';
import '../../../state/settings.dart';
import '../../format.dart';
import '../../layout/lane_layout.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/event_look.dart';

/// Month view: a 4–6 week grid with event bars. Swipe to change month, tap a
/// day to open it.
class MonthView extends ConsumerStatefulWidget {
  const MonthView({super.key});

  @override
  ConsumerState<MonthView> createState() => _MonthViewState();
}

class _MonthViewState extends ConsumerState<MonthView> {
  static const _basePage = 10000;
  late final PageController _controller = PageController(initialPage: _basePage);
  late final DateTime _anchorMonth = startOfMonth(ref.read(focusedDateProvider));

  /// Date asked for by [_jumpTo] while the pages scroll to it: the months
  /// crossed on the way must not replace it.
  DateTime? _pendingJump;

  DateTime _monthForPage(int page) =>
      DateTime(_anchorMonth.year, _anchorMonth.month + page - _basePage, 1);

  int _pageOf(DateTime date) =>
      _basePage +
      (date.year - _anchorMonth.year) * 12 +
      (date.month - _anchorMonth.month);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onPageChanged(int page) {
    final pending = _pendingJump;
    if (pending != null) {
      if (_pageOf(pending) == page) _pendingJump = null;
      return;
    }
    _focusPage(page);
  }

  void _focusPage(int page) {
    final today = ref.read(todayProvider);
    ref
        .read(focusedDateProvider.notifier)
        .set(_pageOf(today) == page ? today : _monthForPage(page));
  }

  /// The user takes over a jump that is still scrolling.
  bool _onPagerScrollStart(ScrollStartNotification n) {
    if (n.depth == 0 && n.dragDetails != null && _pendingJump != null) {
      _pendingJump = null;
      _focusPage(_controller.page!.round());
    }
    return false;
  }

  void _jumpTo(DateTime date) {
    final page = _pageOf(date);
    final current = _controller.page?.round() ?? _basePage;
    if (page != current) {
      _pendingJump = date;
      if ((page - current).abs() <= 2) {
        _controller.animateToPage(page,
            duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
      } else {
        _controller.jumpToPage(page);
      }
    }
    ref.read(focusedDateProvider.notifier).set(date);
  }

  @override
  Widget build(BuildContext context) {
    final firstWeekday = resolveFirstWeekday(context, ref.watch(settingsProvider));
    ref.listen(jumpProvider, (_, next) {
      if (next != null) _jumpTo(next.date);
    });
    return MediaQuery.withClampedTextScaling(
      // Beyond that, the days are too narrow for the text to be of any use.
      maxScaleFactor: 1.3,
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            _WeekdayHeader(firstWeekday: firstWeekday),
            Expanded(
              child: NotificationListener<ScrollStartNotification>(
                onNotification: _onPagerScrollStart,
                child: PageView.builder(
                  controller: _controller,
                  onPageChanged: _onPageChanged,
                  itemBuilder: (context, page) =>
                      _MonthPage(month: _monthForPage(page), firstWeekday: firstWeekday),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekdayHeader extends ConsumerWidget {
  const _WeekdayHeader({required this.firstWeekday});
  final int firstWeekday;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final today = ref.watch(todayProvider);
    final start = startOfWeek(today, firstWeekday);
    final sameMonth = isSameMonth(ref.watch(focusedDateProvider), today);
    // The cells read out their full date.
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: Center(
                  child: Text(
                    DateFormat.EEEEE(context.localeName).format(addDays(start, i)).toUpperCase(),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: sameMonth && addDays(start, i) == today
                          ? scheme.primary
                          : scheme.mutedText,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Sizes of the content of a day, following the font size and the width of
/// the screen.
class _MonthMetrics {
  _MonthMetrics(BuildContext context, double cellWidth)
      : roomy = cellWidth >= 96,
        _scaler = MediaQuery.textScalerOf(context);

  /// Large cells (tablet, phone in landscape).
  final bool roomy;
  final TextScaler _scaler;

  double get chipFontSize => roomy ? 12 : 11;
  double get dayNumberSize => roomy ? 26 : 22;

  double get headerHeight => (_scaler.scale(dayNumberSize) + 5).ceilToDouble();
  double get laneHeight => (_scaler.scale(chipFontSize) * 1.15 + (roomy ? 5 : 3)).ceilToDouble();
  static const laneGap = 2.0;

  /// Room for the number and two events: smaller rows scroll instead.
  double get minRowHeight => headerHeight + 2 * (laneHeight + laneGap) + 4;

  int lanesIn(double rowHeight) => ((rowHeight - headerHeight - 4) / (laneHeight + laneGap)).floor();
}

class _MonthPage extends ConsumerWidget {
  const _MonthPage({required this.month, required this.firstWeekday});

  final DateTime month;
  final int firstWeekday;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = monthGridRows(month, firstWeekday);
    final gridStart = monthGridStart(month, firstWeekday);
    final range = DateRange(gridStart, addDays(gridStart, rows * 7));
    final occurrences = ref.watch(occurrencesProvider(range)).value ?? const [];
    return LayoutBuilder(builder: (context, constraints) {
      final metrics = _MonthMetrics(context, constraints.maxWidth / 7);
      final rowHeight = math.max(constraints.maxHeight / rows, metrics.minRowHeight);
      return SingleChildScrollView(
        primary: false,
        child: Column(
          children: [
            for (var r = 0; r < rows; r++)
              SizedBox(
                height: rowHeight,
                child: _MonthWeekRow(
                  weekStart: addDays(gridStart, r * 7),
                  month: month,
                  occurrences: occurrences,
                  metrics: metrics,
                ),
              ),
          ],
        ),
      );
    });
  }
}

class _MonthWeekRow extends StatelessWidget {
  const _MonthWeekRow({
    required this.weekStart,
    required this.month,
    required this.occurrences,
    required this.metrics,
  });

  final DateTime weekStart;
  final DateTime month;
  final List<EventOccurrence> occurrences;
  final _MonthMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final layout = layoutLanes(weekStart, 7, occurrences);
    final laneExtent = metrics.laneHeight + _MonthMetrics.laneGap;

    return LayoutBuilder(builder: (context, constraints) {
      final colW = constraints.maxWidth / 7;
      final maxLanes = metrics.lanesIn(constraints.maxHeight);
      final clip = layout.clip(maxLanes);

      return Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var d = 0; d < 7; d++)
                Expanded(
                  child: _DayCell(
                    key: ValueKey(addDays(weekStart, d)),
                    day: addDays(weekStart, d),
                    inMonth: isSameMonth(addDays(weekStart, d), month),
                    occurrences: occurrences,
                    metrics: metrics,
                  ),
                ),
            ],
          ),
          // Drawn above the cells, which take the taps and say the events of
          // their day to screen readers.
          Positioned.fill(
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: Stack(
                  children: [
                    for (final item in clip.visible)
                      Positioned(
                        top: metrics.headerHeight + item.lane * laneExtent,
                        left: item.firstDay * colW + 2,
                        width: item.span * colW - 4,
                        height: metrics.laneHeight,
                        child: _MonthChip(item: item, fontSize: metrics.chipFontSize),
                      ),
                    for (var d = 0; d < 7; d++)
                      if (clip.hiddenPerDay[d] > 0)
                        Positioned(
                          top: metrics.headerHeight + (maxLanes - 1) * laneExtent,
                          left: d * colW + 2,
                          width: colW - 4,
                          height: metrics.laneHeight,
                          child: Text(
                            context.l10n.moreEvents(clip.hiddenPerDay[d]),
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: metrics.chipFontSize,
                              height: 1.15,
                              color: scheme.mutedText,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    });
  }
}

class _DayCell extends ConsumerWidget {
  const _DayCell({
    super.key,
    required this.day,
    required this.inMonth,
    required this.occurrences,
    required this.metrics,
  });

  final DateTime day;
  final bool inMonth;

  /// Of the whole month.
  final List<EventOccurrence> occurrences;
  final _MonthMetrics metrics;

  /// "mardi 10 novembre, aujourd'hui, 5 événements : Réunion 09:00, …"
  String _semanticLabel(BuildContext context, bool isToday) {
    final l10n = context.l10n;
    final range = dayRange(day);
    final events = occurrences.where((o) => range.overlaps(o.start, o.end)).toList();
    final date = spokenDate(context, day);
    final titles = events
        .take(3)
        .map((o) => o.allDay
            ? eventTitle(context, o.event)
            : '${eventTitle(context, o.event)} ${formatTime(context, o.start)}')
        .join(', ');
    return '${isToday ? l10n.todayWithDate(date) : date}, '
        '${l10n.eventCount(events.length)}${events.isEmpty ? '' : ': $titles'}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final isToday = day == ref.watch(todayProvider);
    void open() => ref.read(activeViewProvider.notifier).openDay(day);
    return Semantics(
      container: true,
      button: true,
      label: _semanticLabel(context, isToday),
      onTap: open,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: Material(
          color: inMonth ? scheme.gridCell : scheme.gridCellMuted,
          borderRadius: BorderRadius.circular(metrics.roomy ? 12 : 8),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: open,
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 1.5),
                child: DayNumber(
                  day: day.day,
                  isToday: isToday,
                  size: metrics.dayNumberSize,
                  fontSize: metrics.roomy ? 14 : 12,
                  muted: !inMonth,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MonthChip extends ConsumerWidget {
  const _MonthChip({required this.item, required this.fontSize});

  final LaneItem item;
  final double fontSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = EventLook.watch(context, ref, item.occurrence);
    return DecoratedBox(
      decoration: ShapeDecoration(color: look.background, shape: look.shape(barRadius(item, 5))),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                eventTitle(context, item.occurrence.event),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.clip,
                style: look.text(fontSize, weight: FontWeight.w500).copyWith(height: 1.15),
              ),
            ),
            if (look.pending) NotSyncedMark(color: look.foreground, size: 10),
          ],
        ),
      ),
    );
  }
}
