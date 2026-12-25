import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/date_utils.dart';
import '../../../domain/models.dart';
import '../../../state/clock.dart';
import '../../../state/providers.dart';
import '../../../state/settings.dart';
import '../../format.dart';
import '../../navigation.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/event_look.dart';
import 'month_banner.dart';

/// "Planning" view: an infinite list of days with events, in both directions.
class ScheduleView extends ConsumerStatefulWidget {
  const ScheduleView({super.key});

  @override
  ConsumerState<ScheduleView> createState() => _ScheduleViewState();
}

class _ScheduleViewState extends ConsumerState<ScheduleView> {
  final _centerKey = UniqueKey();
  final _scrollViewKey = GlobalKey();
  final _marks = _MarkRegistry();

  /// Heights of the weeks already displayed, by first day.
  final _weekHeights = <DateTime, double>{};
  late DateTime _anchorDay;
  DateTime? _anchorWeek;
  int _generation = 0;
  ScrollController _controller = ScrollController();

  @override
  void initState() {
    super.initState();
    _anchorDay = ref.read(focusedDateProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealAnchorDay());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _jumpTo(DateTime date) {
    final old = _controller;
    setState(() {
      _anchorDay = dateOnly(date);
      _anchorWeek = null;
      _generation++;
      _controller = ScrollController();
    });
    // Dispose once the scroll view has switched to the new controller.
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    ref.read(focusedDateProvider.notifier).set(date);
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealAnchorDay());
  }

  /// Scrolls so that the anchor day (or the next displayed day) is at the top.
  void _revealAnchorDay([int attempt = 0]) {
    if (!mounted) return;
    final ctx = _marks.firstDayFrom(_anchorDay, addDays(_anchorWeek ?? _anchorDay, 7));
    if (ctx == null) {
      // Data not loaded yet: try again on the next frames.
      if (attempt < 60) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _revealAnchorDay(attempt + 1));
      }
      return;
    }
    Scrollable.ensureVisible(ctx, alignment: 0);
  }

  bool _focusUpdateScheduled = false;

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    // Positions are only up to date after the next layout (notifications
    // are sent from jumpTo, before the viewport is laid out again).
    if (!_focusUpdateScheduled) {
      _focusUpdateScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _focusUpdateScheduled = false;
        _updateFocusedDate();
      });
    }
    return false;
  }

  void _updateFocusedDate() {
    if (!mounted) return;
    final viewBox = _scrollViewKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewBox == null || !viewBox.attached) return;
    final top = viewBox.localToGlobal(Offset.zero).dy;
    final date = _marks.dateAt(top + 4);
    if (date != null) ref.read(focusedDateProvider.notifier).set(date);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final firstWeekday = resolveFirstWeekday(context, settings);
    _anchorWeek ??= startOfWeek(_anchorDay, firstWeekday);
    final anchorWeek = _anchorWeek!;

    ref.listen(jumpProvider, (_, next) {
      if (next != null) _jumpTo(next.date);
    });

    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: CustomScrollView(
          key: _scrollViewKey,
          controller: _controller,
          center: _centerKey,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) => _ScheduleWeek(
                  key: ValueKey('w$_generation-${-i - 1}'),
                  weekStart: addDays(anchorWeek, -7 * (i + 1)),
                  anchorDay: _anchorDay,
                  marks: _marks,
                  heights: _weekHeights,
                ),
              ),
            ),
            SliverList(
              key: _centerKey,
              delegate: SliverChildBuilderDelegate(
                (context, i) => _ScheduleWeek(
                  key: ValueKey('w$_generation-$i'),
                  weekStart: addDays(anchorWeek, 7 * i),
                  anchorDay: _anchorDay,
                  marks: _marks,
                  heights: _weekHeights,
                ),
              ),
            ),
          ],
        ),
    );
  }
}

/// Keeps track of the widgets that carry a date, to update the app bar title
/// while scrolling and to scroll to a given day.
class _MarkRegistry {
  final Map<_MarkState, ({DateTime date, bool isDay})> _items = {};

  void add(_MarkState s, DateTime date, bool isDay) => _items[s] = (date: date, isDay: isDay);
  void remove(_MarkState s) => _items.remove(s);

  BuildContext? firstDayFrom(DateTime from, DateTime before) {
    _MarkState? best;
    DateTime? bestDate;
    for (final e in _items.entries) {
      final v = e.value;
      if (!v.isDay || v.date.isBefore(from) || !v.date.isBefore(before)) continue;
      if (bestDate == null || v.date.isBefore(bestDate)) {
        best = e.key;
        bestDate = v.date;
      }
    }
    return best?.context;
  }

  /// Date of the last mark whose top is above [y] (global coordinates).
  DateTime? dateAt(double y) {
    DateTime? best;
    double bestTop = double.negativeInfinity;
    DateTime? firstBelow;
    double firstBelowTop = double.infinity;
    for (final e in _items.entries) {
      final box = e.key.context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= y && top > bestTop) {
        bestTop = top;
        best = e.value.date;
      } else if (top > y && top < firstBelowTop) {
        firstBelowTop = top;
        firstBelow = e.value.date;
      }
    }
    return best ?? firstBelow;
  }
}

class _Mark extends StatefulWidget {
  const _Mark({required this.registry, required this.date, required this.isDay, required this.child});
  final _MarkRegistry registry;
  final DateTime date;
  final bool isDay;
  final Widget child;

  @override
  State<_Mark> createState() => _MarkState();
}

class _MarkState extends State<_Mark> {
  @override
  void initState() {
    super.initState();
    widget.registry.add(this, widget.date, widget.isDay);
  }

  @override
  void didUpdateWidget(_Mark old) {
    super.didUpdateWidget(old);
    widget.registry.add(this, widget.date, widget.isDay);
  }

  @override
  void dispose() {
    widget.registry.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _ScheduleWeek extends ConsumerWidget {
  const _ScheduleWeek({
    super.key,
    required this.weekStart,
    required this.anchorDay,
    required this.marks,
    required this.heights,
  });

  final DateTime weekStart;

  /// The day the user asked for: listed even without any event.
  final DateTime anchorDay;
  final _MarkRegistry marks;
  final Map<DateTime, double> heights;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final weekEnd = addDays(weekStart, 7);
    final occurrences = ref.watch(occurrencesProvider(DateRange(weekStart, weekEnd))).value;
    final today = ref.watch(todayProvider);
    final children = <Widget>[];

    Widget weekLabel(DateTime from) => _Mark(
          registry: marks,
          date: from,
          isDay: false,
          child: _ReadableWidth(
            child: Padding(
              padding: EdgeInsets.fromLTRB(_dayColumnWidth(context) + 16, 12, 16, 8),
              child: Text(
                formatWeekRange(context, from, addDays(weekEnd, -1)),
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.mutedText,
                ),
              ),
            ),
          ),
        );

    for (var i = 0; i < 7; i++) {
      final day = addDays(weekStart, i);
      if (day.day == 1) {
        children.add(_Mark(
          registry: marks,
          date: day,
          isDay: false,
          child: MonthBanner(month: day),
        ));
        children.add(weekLabel(day));
      } else if (i == 0) {
        children.add(weekLabel(day));
      }
      if (occurrences == null) continue;
      final range = dayRange(day);
      final dayOccurrences = occurrences.where((o) => range.overlaps(o.start, o.end)).toList();
      final isToday = day == today;
      if (dayOccurrences.isEmpty && !isToday && day != anchorDay) continue;
      children.add(_Mark(
        registry: marks,
        date: day,
        isDay: true,
        child: _ReadableWidth(
          child: _DayRow(day: day, occurrences: dayOccurrences, isToday: isToday),
        ),
      ));
    }
    final week = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    if (occurrences != null) {
      return _HeightReporter(onHeight: (h) => heights[weekStart] = h, child: week);
    }
    // While it loads, a week takes the height it had. A list only corrects
    // its position for the items below the first visible one: scrolling back
    // up, a week that grew would push everything down.
    return SizedBox(
      height: heights[weekStart] ?? 160,
      child: SingleChildScrollView(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        child: week,
      ),
    );
  }
}

/// Calls [onHeight] after each layout, before the next build.
class _HeightReporter extends SingleChildRenderObjectWidget {
  const _HeightReporter({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHeightReporter(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderHeightReporter renderObject) =>
      renderObject.onHeight = onHeight;
}

class _RenderHeightReporter extends RenderProxyBox {
  _RenderHeightReporter(this.onHeight);

  ValueChanged<double> onHeight;

  @override
  void performLayout() {
    super.performLayout();
    onHeight(size.height);
  }
}

/// Keeps the lines short on a tablet. The margins still scroll the list.
class _ReadableWidth extends StatelessWidget {
  const _ReadableWidth({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: SizedBox(width: double.infinity, child: child),
        ),
      );
}

/// Width of the column of the dates, for the current font size.
double _dayColumnWidth(BuildContext context) =>
    math.max(56, MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.6).scale(48));

class _DayRow extends ConsumerWidget {
  const _DayRow({required this.day, required this.occurrences, required this.isToday});

  final DateTime day;
  final List<EventOccurrence> occurrences;
  final bool isToday;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final date = spokenDate(context, day);
    void open() => ref.read(activeViewProvider.notifier).openDay(day);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _dayColumnWidth(context),
            child: Semantics(
              container: true,
              header: true,
              button: true,
              label: isToday ? context.l10n.todayWithDate(date) : date,
              onTap: open,
              excludeSemantics: true,
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.6,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: open,
                  child: Column(
                    children: [
                      Text(
                        shortWeekday(context, day),
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: isToday ? scheme.primary : scheme.mutedText,
                        ),
                      ),
                      const SizedBox(height: 2),
                      DayNumber(day: day.day, isToday: isToday, size: 36, fontSize: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _events(context, ref),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _events(BuildContext context, WidgetRef ref) {
    // Position of the "now" line: before the first event still to come.
    int? nowIndex;
    if (isToday) {
      nowIndex = ref.watch(currentMinuteProvider.select((now) {
        final i = occurrences.indexWhere((o) => !o.allDay && o.start.isAfter(now));
        return i < 0 ? occurrences.length : i;
      }));
    }
    return [
      if (occurrences.isEmpty)
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => openEventEditor(context,
              start: defaultEventStart(day, ref.read(clockProvider)())),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              context.l10n.nothingPlanned,
              style: TextStyle(color: Theme.of(context).colorScheme.mutedText),
            ),
          ),
        ),
      for (final (i, o) in occurrences.indexed) ...[
        if (i == nowIndex) const _NowLine(),
        EventCard(occurrence: o, day: day, onTap: () => openEventDetails(context, o)),
      ],
      if (nowIndex == occurrences.length) const _NowLine(),
    ];
  }
}

class _NowLine extends StatelessWidget {
  const _NowLine();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.nowIndicator;
    return SizedBox(
      height: 12,
      child: Row(
        children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          Expanded(child: Container(height: 2, color: color)),
        ],
      ),
    );
  }
}
