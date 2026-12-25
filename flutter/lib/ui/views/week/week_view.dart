import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/date_utils.dart';
import '../../../data/event_service.dart';
import '../../../domain/models.dart';
import '../../../domain/reminders.dart';
import '../../../state/clock.dart';
import '../../../state/providers.dart';
import '../../../state/settings.dart';
import '../../event/scope_dialog.dart';
import '../../format.dart';
import '../../navigation.dart';
import '../../widgets/common.dart';
import 'grid_block.dart';
import 'grid_page.dart';
import 'time_grid.dart';

/// Hourly grid of a day, of 3 days or of a week. Swipe horizontally for the
/// other days, pinch to zoom, tap a free slot to place a new event, long press
/// an event to move it or to show its handles.
class WeekView extends ConsumerStatefulWidget {
  const WeekView({super.key, this.dayCount = 7});

  final int dayCount;

  @override
  ConsumerState<WeekView> createState() => _WeekViewState();
}

class _WeekViewState extends ConsumerState<WeekView>
    with SingleTickerProviderStateMixin
    implements GridHost {
  static const _basePage = 10000;

  late final PageController _pageController = PageController(initialPage: _basePage);

  /// First day of [_basePage]: the start of the week, or for a shorter grid
  /// the focused date.
  late DateTime _anchor;
  int? _firstWeekday;
  double? _scrollOffset;
  late double _hourHeight = ref.read(settingsProvider).hourHeight;

  /// Pages on screen (two while swiping).
  final Map<int, GridPageState> _pages = {};

  DateTime _firstDayOf(int page) => addDays(_anchor, widget.dayCount * (page - _basePage));

  int _pageOf(DateTime date) =>
      _basePage + (daysBetween(_anchor, date) / widget.dayCount).floor();

  int get _currentPage =>
      _pageController.hasClients ? _pageController.page?.round() ?? _basePage : _basePage;

  @override
  void didUpdateWidget(WeekView old) {
    super.didUpdateWidget(old);
    if (old.dayCount != widget.dayCount) _firstWeekday = null;
  }

  @override
  void dispose() {
    _edgeTicker.dispose();
    _pageController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Pages and dates
  // ---------------------------------------------------------------------------

  /// Date asked for by [_jumpTo] while the pages scroll to it: the pages
  /// crossed on the way must not replace it.
  DateTime? _pendingJump;

  void _onPageChanged(int page) {
    if (_drag == null) ref.read(gridBlockProvider.notifier).clear();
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
        .set(_pageOf(today) == page ? today : _firstDayOf(page));
  }

  /// The user takes over a jump that is still scrolling.
  bool _onPagerScrollStart(ScrollStartNotification n) {
    if (n.depth == 0 && n.dragDetails != null && _pendingJump != null) {
      _pendingJump = null;
      _focusPage(_currentPage);
    }
    return false;
  }

  void _jumpTo(DateTime date) {
    final page = _pageOf(date);
    final current = _currentPage;
    if (page == current) {
      if (date == ref.read(todayProvider)) _pages[page]?.revealNow();
    } else if ((page - current).abs() <= 2) {
      _pendingJump = date;
      _pageController.animateToPage(page,
          duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    } else {
      _pendingJump = date;
      _pageController.jumpToPage(page);
    }
    ref.read(focusedDateProvider.notifier).set(date);
  }

  /// The hour before now, or the start of the working day when today is not
  /// on screen.
  double get _defaultOffset {
    final now = ref.read(clockProvider)();
    final hour = _pageOf(now) == _currentPage ? (now.hour - 1).clamp(0, 18) : 7;
    return offsetOfHour(hour, _hourHeight);
  }

  // ---------------------------------------------------------------------------
  // Pages → view
  // ---------------------------------------------------------------------------

  @override
  void attach(int page, GridPageState state) => _pages[page] = state;

  @override
  void detach(int page, GridPageState state) {
    if (_pages[page] == state) _pages.remove(page);
  }

  @override
  void onScrolled(double offset) => _scrollOffset = offset;

  @override
  void onZoom(double hourHeight, {bool end = false}) {
    setState(() => _hourHeight = hourHeight);
    if (end) ref.read(settingsProvider.notifier).setHourHeight(hourHeight);
  }

  @override
  void onSlotTap(DateTime day, int minute) {
    final block = ref.read(gridBlockProvider);
    if (block?.phase == GridBlockPhase.saving) return;
    if (block != null && !block.isNew) {
      ref.read(gridBlockProvider.notifier).clear();
    } else {
      _placeNewEvent(day, minute, GridBlockPhase.adjusting);
    }
  }

  /// A new event of the usual length in the half hour that was touched.
  GridBlock _placeNewEvent(DateTime day, int minute, GridBlockPhase phase) {
    final from = math.min(minute, 24 * 60 - 1) ~/ 30 * 30;
    final length = ref.read(settingsProvider).defaultDurationMinutes;
    final block = GridBlock(
      start: DateTime(day.year, day.month, day.day, 0, from),
      end: DateTime(day.year, day.month, day.day, 0, from + length),
      phase: phase,
    );
    ref.read(gridBlockProvider.notifier).show(block);
    return block;
  }

  @override
  Future<void> onBlockTap() async {
    final block = ref.read(gridBlockProvider);
    if (block == null || block.phase != GridBlockPhase.adjusting) return;
    final occurrence = block.occurrence;
    if (occurrence == null) {
      await openEventEditor(context, start: block.start, end: block.end);
    } else {
      await openEventDetails(context, occurrence);
    }
    if (mounted) ref.read(gridBlockProvider.notifier).clear();
  }

  // ---------------------------------------------------------------------------
  // Moving and resizing. The gestures belong to the view, not to the tiles: the
  // block outlives the page it was taken from.
  // ---------------------------------------------------------------------------

  _Drag? _drag;

  void _onLongPressStart(LongPressStartDetails details) {
    final page = _pages[_currentPage];
    if (page == null || page.pinching || !page.isOnGrid(details.globalPosition)) return;
    if (ref.read(gridBlockProvider)?.phase == GridBlockPhase.saving) return;
    switch (_targetAt(details.globalPosition)) {
      case final GridHandle handle:
        onHandleGrab(handle, details.globalPosition);
      case final GridBlock block:
        _startDrag(block, null, details.globalPosition);
      case final EventOccurrence occurrence:
        final calendar = ref.read(calendarsByIdProvider)[occurrence.event.calendarId];
        if (calendar == null || calendar.readOnly) {
          showSnack(context, context.l10n.readOnlyCalendar);
          return;
        }
        _startDrag(
            GridBlock(occurrence: occurrence, start: occurrence.start, end: occurrence.end),
            null,
            details.globalPosition);
      default:
        final spot = page.spotAt(details.globalPosition);
        _startDrag(_placeNewEvent(spot.day, spot.minute, GridBlockPhase.dragging), null,
            details.globalPosition);
    }
    HapticFeedback.mediumImpact();
  }

  /// What the tiles of the grid declared (with [MetaData]) under a finger.
  Object? _targetAt(Offset position) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, position, View.of(context).viewId);
    return result.path
        .map((entry) => entry.target)
        .whereType<RenderMetaData>()
        .map((target) => target.metaData as Object?)
        .firstWhere((data) => data != null, orElse: () => null);
  }

  @override
  void onHandleGrab(GridHandle handle, Offset position) {
    final block = ref.read(gridBlockProvider);
    if (block != null && block.phase != GridBlockPhase.saving) _startDrag(block, handle, position);
  }

  void _startDrag(GridBlock block, GridHandle? handle, Offset position) {
    final spot = _pages[_currentPage]?.spotAt(position);
    if (spot == null) return;
    _drag = _Drag(
        origin: block, handle: handle, day: spot.day, minute: spot.minute, finger: position);
    ref.read(gridBlockProvider.notifier).show(block.copyWith(phase: GridBlockPhase.dragging));
  }

  @override
  void onDragMove(Offset position) {
    final drag = _drag;
    if (drag == null) return;
    drag.finger = position;
    _followFinger();
    final page = _pages[_currentPage];
    if (page != null &&
        (page.verticalEdge(position) != 0 || _sideEdge(page) != 0) &&
        !_edgeTicker.isActive) {
      _lastTick = Duration.zero;
      _sideTime = Duration.zero;
      _edgeTicker.start();
    }
  }

  void _followFinger() {
    final drag = _drag;
    final page = _pages[_currentPage];
    final block = ref.read(gridBlockProvider);
    if (drag == null || page == null || block == null) return;
    final spot = page.spotAt(drag.finger);
    final minutes = spot.minute - drag.minute;
    final origin = drag.origin;
    final span = switch (drag.handle) {
      null => moveSpan(origin.start, origin.end,
          days: daysBetween(drag.day, spot.day), minutes: minutes),
      final handle => handle.resize(origin, minutes),
    };
    if (span.start == block.start && span.end == block.end) return;
    HapticFeedback.selectionClick();
    ref.read(gridBlockProvider.notifier).show(block.copyWith(start: span.start, end: span.end));
  }

  @override
  void onDragEnd() {
    final drag = _drag;
    _drag = null;
    _edgeTicker.stop();
    final block = ref.read(gridBlockProvider);
    if (drag == null || block == null) return;
    final changed = block.start != drag.origin.start || block.end != drag.origin.end;
    if (changed && !block.isNew) {
      _save(block.copyWith(phase: GridBlockPhase.saving));
    } else {
      ref
          .read(gridBlockProvider.notifier)
          .show(block.copyWith(phase: GridBlockPhase.adjusting));
    }
  }

  @override
  void onDragCancel() {
    final drag = _drag;
    if (drag == null) return;
    _drag = null;
    _edgeTicker.stop();
    ref.read(gridBlockProvider.notifier).clear();
  }

  // Near an edge the grid scrolls, or turns the page, under the finger.

  late final Ticker _edgeTicker = createTicker(_onEdgeTick);
  Duration _lastTick = Duration.zero;
  Duration _sideTime = Duration.zero;

  int _sideEdge(GridPageState page) =>
      _drag?.handle == null && _drag != null ? page.horizontalEdge(_drag!.finger) : 0;

  void _onEdgeTick(Duration elapsed) {
    final step = elapsed - _lastTick;
    _lastTick = elapsed;
    final drag = _drag;
    final page = _pages[_currentPage];
    if (drag == null || page == null) return;
    final vertical = page.verticalEdge(drag.finger);
    final side = _sideEdge(page);
    if (vertical == 0 && side == 0) {
      _edgeTicker.stop();
      return;
    }
    page.scrollBy(vertical * step.inMicroseconds / Duration.microsecondsPerSecond * 480);
    _sideTime = side == 0 ? Duration.zero : _sideTime + step;
    if (_sideTime > const Duration(milliseconds: 700)) {
      _sideTime = Duration.zero;
      _pageController.animateToPage(_currentPage + side,
          duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    }
    _followFinger();
  }

  // ---------------------------------------------------------------------------
  // Saving
  // ---------------------------------------------------------------------------

  Future<void> _save(GridBlock block) async {
    final blocks = ref.read(gridBlockProvider.notifier);
    final service = ref.read(eventServiceProvider);
    final revision = ref.read(dataRevisionProvider.notifier);
    final container = ProviderScope.containerOf(context, listen: false);
    // The user may leave the view before the server answers.
    final screen = Navigator.of(context).context;
    final l10n = context.l10n;
    final occurrence = block.occurrence!;
    final event = occurrence.event;
    final moved = EventOccurrence(
        event: event, start: block.start, end: block.end, color: occurrence.color);
    final message = l10n.eventMoved(
        '${formatShortDate(context, block.start)}, ${formatOccurrenceTime(context, moved)}');
    blocks.show(block);

    final edited = event.copyWith(
        start: block.start, end: block.end, reminders: await _reminders(container, event));
    var scope = RecurrenceScope.all;
    if (event.isPartOfSeries) {
      final options = await service.scopesFor(occurrence, edited);
      if (!mounted) return blocks.clear();
      final chosen = await askRecurrenceScope(context,
          title: l10n.editRecurringTitle, confirmLabel: l10n.ok, options: options);
      if (chosen == null) {
        blocks.clear();
        return;
      }
      scope = chosen;
    }
    if (!screen.mounted) return;
    final saved = await runGuarded(screen, () async {
      try {
        await service.update(original: occurrence, edited: edited, scope: scope);
      } finally {
        // Even when refused: the event may have been downloaded again.
        revision.bump();
      }
    });
    // The event is drawn at its new place before the block disappears.
    final range = _pages[_currentPage]?.range;
    if (mounted && range != null) await _settled(container.read(occurrencesProvider(range).future));
    blocks.clear();
    if (!saved || !screen.mounted) return;
    ScaffoldMessenger.of(screen)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        // Undoing an edit of a series would leave a second exception, or a
        // second series: only offered when it really restores what was there.
        action: event.isPartOfSeries
            ? null
            : SnackBarAction(
                label: l10n.undo,
                onPressed: () => _undo(screen, container, occurrence),
              ),
      ));
  }

  static Future<void> _undo(
          BuildContext screen, ProviderContainer container, EventOccurrence before) =>
      runGuarded(screen, () async {
        // Read again: saving changed its version on the server.
        final stored = await container.read(repositoryProvider).getEvent(before.event.id);
        if (stored == null) {
          if (screen.mounted) showSnack(screen, screen.l10n.eventDeletedElsewhere);
          return;
        }
        final reminders = await _reminders(container, stored);
        try {
          await container.read(eventServiceProvider).update(
                original: EventOccurrence(
                    event: stored, start: stored.start, end: stored.end, color: before.color),
                edited:
                    stored.copyWith(start: before.start, end: before.end, reminders: reminders),
              );
        } finally {
          container.read(dataRevisionProvider.notifier).bump();
        }
      });

  /// The reminders of a stored [event] with those that are only on this device:
  /// saving the event without them would delete them.
  static Future<List<Reminder>> _reminders(ProviderContainer container, CalendarEvent event) async {
    final keys = deviceReminderKeys(event).toSet();
    return effectiveReminders(event, await container.read(repositoryProvider).localReminders(keys));
  }

  static Future<void> _settled(Future<void> future) => future.then((_) {}, onError: (_) {});

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final firstWeekday = resolveFirstWeekday(context, settings);
    if (_firstWeekday != firstWeekday) {
      final anchored = _firstWeekday != null && widget.dayCount != 7;
      _firstWeekday = firstWeekday;
      if (!anchored) {
        final focused = ref.read(focusedDateProvider);
        final current = _currentPage;
        _anchor = widget.dayCount == 7 ? startOfWeek(focused, firstWeekday) : focused;
        if (current != _basePage) {
          WidgetsBinding.instance
              .addPostFrameCallback((_) => _pageController.jumpToPage(_basePage));
        }
      }
    }
    ref.listen(jumpProvider, (_, next) {
      if (next != null) _jumpTo(next.date);
    });

    return MediaQuery.withClampedTextScaling(
      // Beyond that, the columns are too narrow for the text to be of any use.
      maxScaleFactor: switch (widget.dayCount) { 1 => 2, 3 => 1.6, _ => 1.3 },
      child: GestureDetector(
        excludeFromSemantics: true,
        onLongPressStart: _onLongPressStart,
        onLongPressMoveUpdate: (details) => onDragMove(details.globalPosition),
        onLongPressEnd: (_) => onDragEnd(),
        onLongPressCancel: onDragCancel,
        child: NotificationListener<ScrollStartNotification>(
          onNotification: _onPagerScrollStart,
          child: PageView.builder(
            controller: _pageController,
            onPageChanged: _onPageChanged,
            itemBuilder: (context, page) => GridPage(
              key: ValueKey(page),
              host: this,
              index: page,
              firstDay: _firstDayOf(page),
              dayCount: widget.dayCount,
              hourHeight: _hourHeight,
              initialScrollOffset: _scrollOffset ?? _defaultOffset,
            ),
          ),
        ),
      ),
    );
  }
}

/// A finger moving the [GridBlock], or one of its handles.
class _Drag {
  _Drag({
    required this.origin,
    required this.handle,
    required this.day,
    required this.minute,
    required this.finger,
  });

  /// The block when it was taken, and where the finger was then.
  final GridBlock origin;
  final DateTime day;
  final int minute;

  /// Null when the whole block moves.
  final GridHandle? handle;

  /// Position of the finger on the screen: the grid scrolls under it.
  Offset finger;
}
