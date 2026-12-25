import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/date_utils.dart';
import '../../../domain/models.dart';
import '../../../state/clock.dart';
import '../../../state/providers.dart';
import '../../format.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/event_look.dart';
import 'all_day_area.dart';
import 'grid_block.dart';
import 'time_grid.dart';

const double _minHourHeight = 28;
const double _maxHourHeight = 160;

/// What the pages of the grid ask of the view that holds them.
abstract interface class GridHost {
  void attach(int page, GridPageState state);
  void detach(int page, GridPageState state);

  void onScrolled(double offset);
  void onZoom(double hourHeight, {bool end});

  /// A free slot was tapped, at [minute] of [day].
  void onSlotTap(DateTime day, int minute);
  void onBlockTap();

  /// A handle of the [GridBlock] was touched, at a [position] on the screen.
  void onHandleGrab(GridHandle handle, Offset position);
  void onDragMove(Offset position);
  void onDragEnd();
  void onDragCancel();
}

/// One page of the hourly grid: [dayCount] days from [firstDay].
class GridPage extends ConsumerStatefulWidget {
  const GridPage({
    super.key,
    required this.host,
    required this.index,
    required this.firstDay,
    required this.dayCount,
    required this.hourHeight,
    required this.initialScrollOffset,
  });

  final GridHost host;
  final int index;
  final DateTime firstDay;
  final int dayCount;
  final double hourHeight;
  final double initialScrollOffset;

  @override
  ConsumerState<GridPage> createState() => GridPageState();
}

class GridPageState extends ConsumerState<GridPage> {
  late final ScrollController _scroll =
      ScrollController(initialScrollOffset: widget.initialScrollOffset)
        ..addListener(() => widget.host.onScrolled(_scroll.offset));

  final _viewportKey = GlobalKey();

  /// The day columns, which scroll inside the viewport.
  final _columnsKey = GlobalKey();

  // Pinch-to-zoom state (handled with raw pointers so that one-finger
  // scrolling keeps working normally).
  final Map<int, Offset> _pointers = {};
  double? _pinchStartDistance;
  double? _pinchStartHourHeight;
  double? _pinchFocalContentHours;
  double? _pinchFocalViewportY;
  bool _allDayExpanded = false;

  DateRange get range => DateRange(widget.firstDay, addDays(widget.firstDay, widget.dayCount));

  @override
  void initState() {
    super.initState();
    widget.host.attach(widget.index, this);
  }

  @override
  void dispose() {
    widget.host.detach(widget.index, this);
    _scroll.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Geometry, for the block under the user's finger
  // ---------------------------------------------------------------------------

  RenderBox get _viewport => _viewportKey.currentContext!.findRenderObject()! as RenderBox;
  RenderBox get _columns => _columnsKey.currentContext!.findRenderObject()! as RenderBox;

  /// Whether a position on the screen is on the hourly grid.
  bool isOnGrid(Offset position) =>
      _viewport.size.contains(_viewport.globalToLocal(position)) &&
      _columns.globalToLocal(position).dx >= 0;

  /// The day and the minute at a position on the screen, or the closest ones.
  ({DateTime day, int minute}) spotAt(Offset position) {
    final local = _columns.globalToLocal(position);
    final column = local.dx ~/ (_columns.size.width / widget.dayCount);
    return (
      day: addDays(widget.firstDay, column.clamp(0, widget.dayCount - 1)),
      minute: (local.dy / widget.hourHeight * 60).round().clamp(0, 24 * 60),
    );
  }

  /// How close a position is to the top (-1 at the edge) or to the bottom (1)
  /// of the visible hours; 0 in the middle.
  double verticalEdge(Offset position) {
    const zone = 48.0;
    final y = _viewport.globalToLocal(position).dy;
    final bottom = _viewport.size.height - MediaQuery.paddingOf(context).bottom;
    if (y < zone) return math.max(-1, (y - zone) / zone);
    if (y > bottom - zone) return math.min(1, (y - bottom + zone) / zone);
    return 0;
  }

  /// -1 before the first day (over the hours), 1 at the end of the last one.
  int horizontalEdge(Offset position) {
    const zone = 14.0;
    final x = _columns.globalToLocal(position).dx;
    return x < -zone ? -1 : (x > _columns.size.width - zone ? 1 : 0);
  }

  void scrollBy(double delta) {
    if (delta == 0) return;
    final position = _scroll.position;
    _scroll.jumpTo((position.pixels + delta).clamp(0.0, position.maxScrollExtent));
  }

  /// Scrolls to the current time.
  void revealNow() {
    final hour = (ref.read(clockProvider)().hour - 1).clamp(0, 23);
    _scroll.animateTo(
        math.min(offsetOfHour(hour, widget.hourHeight), _scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
  }

  // ---------------------------------------------------------------------------
  // Pinch to zoom
  // ---------------------------------------------------------------------------

  bool get pinching => _pointers.length >= 2;

  void _onPointerDown(PointerDownEvent e) {
    // A second finger does not zoom the grid under a block being dragged.
    if (_pointers.isNotEmpty &&
        ref.read(gridBlockProvider)?.phase == GridBlockPhase.dragging) {
      return;
    }
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 2) {
      final pts = _pointers.values.toList();
      _pinchStartDistance = (pts[0] - pts[1]).distance;
      _pinchStartHourHeight = widget.hourHeight;
      final focalY = (pts[0].dy + pts[1].dy) / 2;
      _pinchFocalViewportY = focalY;
      _pinchFocalContentHours = (_scroll.offset + focalY) / widget.hourHeight;
      setState(() {});
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    if (!pinching || _pinchStartDistance == null || _pinchStartDistance! < 10) return;
    final pts = _pointers.values.toList();
    final distance = (pts[0] - pts[1]).distance;
    final h = (_pinchStartHourHeight! * distance / _pinchStartDistance!)
        .clamp(_minHourHeight, _maxHourHeight);
    widget.host.onZoom(h, end: false);
    final offset = _pinchFocalContentHours! * h - _pinchFocalViewportY!;
    if (_scroll.hasClients) {
      // Extent once the grid has its new height; negative when the whole
      // day fits in the viewport (tall screens zoomed out).
      final maxExtent =
          math.max(0.0, _scroll.position.maxScrollExtent + 24 * (h - widget.hourHeight));
      _scroll.jumpTo(offset.clamp(0.0, maxExtent));
    }
  }

  void _onPointerUp(PointerEvent e) {
    final wasPinching = pinching;
    _pointers.remove(e.pointer);
    if (wasPinching && !pinching) {
      _pinchStartDistance = null;
      widget.host.onZoom(widget.hourHeight, end: true);
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final occurrences = ref.watch(occurrencesProvider(range)).value ?? const [];
    final allDay = <EventOccurrence>[];
    final timed = <EventOccurrence>[];
    for (final o in occurrences) {
      if (o.allDay || o.end.difference(o.start) >= const Duration(hours: 24)) {
        allDay.add(o);
      } else {
        timed.add(o);
      }
    }
    final days = [for (var i = 0; i < widget.dayCount; i++) addDays(widget.firstDay, i)];
    // The headers, the all-day area and the grid share it, to stay aligned.
    final gutter = hourGutterWidth(context);

    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          if (days.length > 1) _DayHeaders(days: days, gutter: gutter),
          AllDayArea(
            firstDay: widget.firstDay,
            dayCount: widget.dayCount,
            gutter: gutter,
            // A single day needs no row of its own for its date.
            leading: days.length > 1
                ? null
                : Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: _DayHeader(day: days.single, letters: 3, size: 36),
                  ),
            occurrences: allDay,
            maxHeight: constraints.maxHeight * 0.4,
            expanded: _allDayExpanded,
            onToggle: () => setState(() => _allDayExpanded = !_allDayExpanded),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: Listener(
              key: _viewportKey,
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerUp,
              child: SingleChildScrollView(
                controller: _scroll,
                physics: pinching ? const NeverScrollableScrollPhysics() : null,
                child: TimeGrid(
                  columnsKey: _columnsKey,
                  host: widget.host,
                  days: days,
                  occurrences: timed,
                  hourHeight: widget.hourHeight,
                  gutter: gutter,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DayHeaders extends StatelessWidget {
  const _DayHeaders({required this.days, required this.gutter});

  final List<DateTime> days;
  final double gutter;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(top: 4, bottom: 4, left: gutter),
        child: LayoutBuilder(builder: (context, constraints) {
          final width = constraints.maxWidth / days.length;
          // As on a phone in Google Calendar: M, T, W… when room is short.
          final letters = width < MediaQuery.textScalerOf(context).scale(60) ? 1 : 3;
          return Row(
            children: [
              for (final d in days)
                Expanded(child: _DayHeader(day: d, letters: letters, size: 30, opensDay: true)),
            ],
          );
        }),
      );
}

/// Weekday and number of a day. Read out as a full date.
class _DayHeader extends ConsumerWidget {
  const _DayHeader({
    required this.day,
    required this.letters,
    required this.size,
    this.opensDay = false,
  });

  final DateTime day;

  /// Length of the weekday: 1 or 3 letters.
  final int letters;
  final double size;
  final bool opensDay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final isToday = day == ref.watch(todayProvider);
    final weekday =
        letters == 1 ? DateFormat.EEEEE(context.localeName).format(day) : shortWeekday(context, day);
    final date = spokenDate(context, day);
    final onTap =
        opensDay ? () => ref.read(activeViewProvider.notifier).openDay(day) : null;
    return Semantics(
      container: true,
      header: true,
      button: opensDay,
      label: isToday ? context.l10n.todayWithDate(date) : date,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
          children: [
            Text(
              weekday,
              maxLines: 1,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: isToday ? scheme.primary : scheme.mutedText,
              ),
            ),
            const SizedBox(height: 2),
            DayNumber(day: day.day, isToday: isToday, size: size, fontSize: size * 0.55),
          ],
        ),
      ),
    );
  }
}
