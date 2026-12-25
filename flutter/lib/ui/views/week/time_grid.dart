import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/date_utils.dart';
import '../../../domain/models.dart';
import '../../../state/clock.dart';
import '../../format.dart';
import '../../layout/day_layout.dart';
import '../../navigation.dart';
import '../../theme.dart';
import '../../widgets/event_look.dart';
import 'grid_block.dart';
import 'grid_page.dart';

const double _hourLabelSize = 11;

/// Width of the column of hours: that of the widest label, so that "12:00" is
/// complete at any font size.
double hourGutterWidth(BuildContext context) {
  final painter = TextPainter(
    text: TextSpan(
        text: formatHourLabel(context, 12),
        style: DefaultTextStyle.of(context).style.copyWith(fontSize: _hourLabelSize)),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final width = painter.width;
  painter.dispose();
  return math.max(48, width.ceilToDouble() + 16);
}

/// Where to scroll for [hour] to be at the top, with its whole label.
double offsetOfHour(int hour, double hourHeight) => math.max(0, hour * hourHeight - 14);

/// The hours of a few days, with their events and the block being placed.
class TimeGrid extends StatelessWidget {
  const TimeGrid({
    super.key,
    required this.columnsKey,
    required this.host,
    required this.days,
    required this.occurrences,
    required this.hourHeight,
    required this.gutter,
  });

  final Key columnsKey;
  final GridHost host;
  final List<DateTime> days;
  final List<EventOccurrence> occurrences;
  final double hourHeight;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final totalHeight = hourHeight * 24;
    final labelHeight = MediaQuery.textScalerOf(context).scale(_hourLabelSize) * 1.2;
    return Padding(
      // The last hour scrolls above the system bar and the "+" button.
      padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom + 80),
      child: SizedBox(
        height: totalHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: gutter,
              // The events already tell their time to screen readers.
              child: ExcludeSemantics(
                child: Stack(
                  children: [
                    for (var h = 1; h < 24; h++)
                      Positioned(
                        top: h * hourHeight - labelHeight / 2,
                        right: 8,
                        child: Text(
                          formatHourLabel(context, h),
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                              fontSize: _hourLabelSize, height: 1.2, color: scheme.mutedText),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: SizedBox(
                key: columnsKey,
                child: LayoutBuilder(builder: (context, constraints) {
                  final colW = constraints.maxWidth / days.length;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _HourCellsPainter(
                              hourHeight: hourHeight,
                              columns: days.length,
                              color: scheme.gridCell,
                            ),
                          ),
                        ),
                      ),
                      for (final (i, day) in days.indexed)
                        Positioned(
                          left: i * colW,
                          width: colW,
                          top: 0,
                          bottom: 0,
                          child: _DayColumn(
                            host: host,
                            day: day,
                            occurrences: occurrences,
                            hourHeight: hourHeight,
                          ),
                        ),
                      Positioned.fill(
                        child: IgnorePointer(
                          child: _NowIndicator(days: days, columnWidth: colW, hourHeight: hourHeight),
                        ),
                      ),
                      Positioned.fill(
                        child: _BlockLayer(
                            host: host, days: days, columnWidth: colW, hourHeight: hourHeight),
                      ),
                    ],
                  );
                }),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A rounded cell for each hour of each day. The gaps between the cells are on
/// the hours.
class _HourCellsPainter extends CustomPainter {
  _HourCellsPainter({required this.hourHeight, required this.columns, required this.color});

  final double hourHeight;
  final int columns;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final width = size.width / columns;
    final radius = Radius.circular(columns == 1 ? 12 : 8);
    for (var c = 0; c < columns; c++) {
      for (var h = 0; h < 24; h++) {
        canvas.drawRRect(
          RRect.fromLTRBR(c * width + 0.5, h * hourHeight + 1, (c + 1) * width - 1.5,
              (h + 1) * hourHeight - 1, radius),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_HourCellsPainter old) =>
      old.hourHeight != hourHeight || old.columns != columns || old.color != color;
}

class _DayColumn extends ConsumerWidget {
  const _DayColumn({
    required this.host,
    required this.day,
    required this.occurrences,
    required this.hourHeight,
  });

  final GridHost host;
  final DateTime day;
  final List<EventOccurrence> occurrences;
  final double hourHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final positioned = layoutDay(day, occurrences);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      button: true,
      label: context.l10n.createEventOn(spokenDate(context, day)),
      onTap: () =>
          openEventEditor(context, start: defaultEventStart(day, ref.read(clockProvider)())),
      child: LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTapUp: (details) =>
              host.onSlotTap(day, (details.localPosition.dy / hourHeight * 60).floor()),
          child: Stack(
            children: [
              for (final p in positioned)
                Positioned(
                  top: p.startMinutes / 60 * hourHeight + 1,
                  height: math.max(12, (p.endMinutes - p.startMinutes) / 60 * hourHeight - 2),
                  left: p.left * width + 0.5,
                  width: p.width * width - 2,
                  child: _EventTile(occurrence: p.occurrence, day: day),
                ),
            ],
          ),
        );
      }),
    );
  }
}

class _EventTile extends ConsumerWidget {
  const _EventTile({required this.occurrence, required this.day});

  final EventOccurrence occurrence;
  final DateTime day;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = occurrence;
    final look = EventLook.watch(context, ref, o);
    // The block being moved is drawn above; this is where it comes from.
    final moving = ref.watch(gridBlockProvider.select((b) => b?.occurrence?.key == o.key));
    void open() => openEventDetails(context, o);
    return Semantics(
      container: true,
      button: true,
      label: eventSemanticLabel(context, ref, o, day: day),
      onTap: open,
      excludeSemantics: true,
      child: MetaData(
        metaData: o,
        child: Opacity(
          opacity: moving ? 0.4 : 1,
          child: Material(
            color: look.background,
            shape: look.shape(BorderRadius.circular(8)),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: open,
              child: _TileText(
                title: eventTitle(context, o.event),
                start: o.start,
                end: o.end,
                location: o.event.location,
                style: look.text,
                pendingColor: look.pending ? look.foreground : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Title, time and place of an event, as far as they fit in its tile: the
/// title first, on several lines, then whole lines only. A time is never cut.
class _TileText extends StatelessWidget {
  const _TileText({
    required this.title,
    required this.start,
    required this.end,
    required this.style,
    this.location,
    this.timeFirst = false,
    this.pendingColor,
  });

  final String title;
  final DateTime start;
  final DateTime end;
  final String? location;
  final TextStyle Function(double size, {FontWeight weight}) style;

  /// For a block being placed: its time matters more than its title.
  final bool timeFirst;

  /// Color of the "not synced" mark, null without it.
  final Color? pendingColor;

  static const _markSize = 12.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
        final scaler = MediaQuery.textScalerOf(context);
        final narrow = constraints.maxWidth < scaler.scale(80);
        final size = narrow ? 11.0 : 13.0;
        final titleStyle = style(size, weight: FontWeight.w600).copyWith(height: 1.2);
        final detailStyle = style(size - 1).copyWith(height: 1.2);
        final line = scaler.scale(size) * 1.2;
        final padding = EdgeInsets.fromLTRB(
          narrow ? 4 : 8,
          // The handle of a block is on its top edge.
          constraints.maxHeight < line + 6 ? 0 : (timeFirst ? 5 : 3),
          // A narrow tile has its mark under the text, not beside it.
          pendingColor == null || narrow ? 2 : _markSize + 4,
          0,
        );
        final height = constraints.maxHeight - padding.top;
        final lines = math.max(1, height ~/ line);
        final room = constraints.maxWidth - padding.horizontal;

        double widthOf(String text, TextStyle style) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(style)),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width;
        }

        /// The time as complete as it fits in [width]: nothing rather than a
        /// part of an hour, which the place on the grid tells anyway.
        String? timeWithin(double width, {String prefix = ''}) => [
              '$prefix${formatTime(context, start)} – ${formatTime(context, end)}',
              '$prefix${formatTime(context, start)}',
            ].where((time) => widthOf(time, detailStyle) <= width).firstOrNull;

        Widget oneLine(String text, TextStyle style) => Text(text,
            maxLines: 1, softWrap: false, overflow: TextOverflow.clip, style: style);

        final Widget text;
        if (lines == 1) {
          final time = timeWithin(room - widthOf(title, titleStyle), prefix: ', ');
          text = Row(
            children: [
              Flexible(child: oneLine(title, titleStyle)),
              if (time != null) oneLine(time, detailStyle),
            ],
          );
        } else {
          final time = narrow && !timeFirst ? null : timeWithin(room);
          final place = !narrow && lines > 2 && (location?.isNotEmpty ?? false) ? location : null;
          final details = [?time, ?place].length * scaler.scale(size - 1) * 1.2;
          final titleLines = math.max(1, (height - details) ~/ line);
          text = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (time != null && timeFirst) oneLine(time, detailStyle),
              Text(
                title,
                maxLines: narrow ? titleLines : math.min(4, titleLines),
                overflow: TextOverflow.clip,
                style: titleStyle,
              ),
              if (time != null && !timeFirst) oneLine(time, detailStyle),
              if (place != null)
                Text(place, maxLines: 1, overflow: TextOverflow.ellipsis, style: detailStyle),
            ],
          );
        }
        return Stack(
          children: [
            // Rounding of the line heights must not count as an overflow.
            Positioned.fill(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minHeight: 0,
                maxHeight: double.infinity,
                child: Padding(padding: padding, child: text),
              ),
            ),
            if (pendingColor != null)
              Positioned(
                top: narrow ? null : 3,
                bottom: narrow ? 1 : null,
                right: 2,
                child: NotSyncedMark(color: pendingColor!, size: _markSize),
              ),
          ],
        );
      });
}

/// The [GridBlock], above the events of the days it covers.
class _BlockLayer extends ConsumerWidget {
  const _BlockLayer({
    required this.host,
    required this.days,
    required this.columnWidth,
    required this.hourHeight,
  });

  final GridHost host;
  final List<DateTime> days;
  final double columnWidth;
  final double hourHeight;

  /// Touch area of a handle.
  static const _handleSize = 44.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final block = ref.watch(gridBlockProvider);
    if (block == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final color = block.occurrence?.color ?? scheme.primary;
    final children = <Widget>[];
    for (final (i, day) in days.indexed) {
      final minutes = minutesOnDay(day, block.start, block.end);
      if (minutes == null) continue;
      final top = minutes.start / 60 * hourHeight;
      final height = math.max(12.0, (minutes.end - minutes.start) / 60 * hourHeight);
      final left = i * columnWidth;
      children.add(Positioned(
        key: ValueKey(i),
        top: top,
        left: left,
        width: columnWidth - 1,
        height: height,
        child: MetaData(
          metaData: block,
          child: Opacity(
            opacity: block.phase == GridBlockPhase.saving ? 0.7 : 1,
            child: _BlockBody(block: block, onTap: host.onBlockTap),
          ),
        ),
      ));
      if (block.phase == GridBlockPhase.saving) continue;
      if (isSameDay(block.start, day)) {
        children.add(_handle(GridHandle.start, color, left + 14, top));
      }
      if (!block.end.isAfter(dayFrom(day, 1))) {
        children.add(_handle(GridHandle.end, color, left + columnWidth - 15, top + height));
      }
    }
    return Stack(clipBehavior: Clip.none, children: children);
  }

  Widget _handle(GridHandle handle, Color color, double x, double y) => Positioned(
        key: ValueKey(handle),
        left: x - _handleSize / 2,
        top: y - _handleSize / 2,
        width: _handleSize,
        height: _handleSize,
        child: ExcludeSemantics(
          child: MetaData(
            metaData: handle,
            behavior: HitTestBehavior.translucent,
            child: GestureDetector(
              // Taps go through to the block.
              behavior: HitTestBehavior.translucent,
              dragStartBehavior: DragStartBehavior.down,
              onVerticalDragStart: (details) => host.onHandleGrab(handle, details.globalPosition),
              onVerticalDragUpdate: (details) => host.onDragMove(details.globalPosition),
              onVerticalDragEnd: (_) => host.onDragEnd(),
              onVerticalDragCancel: host.onDragCancel,
              child: Center(
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: 3),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

class _BlockBody extends ConsumerWidget {
  const _BlockBody({required this.block, required this.onTap});

  final GridBlock block;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final occurrence = block.occurrence;
    final look = occurrence == null ? null : EventLook.watch(context, ref, occurrence);
    final foreground = look?.foreground ?? scheme.onPrimaryContainer;
    final title = occurrence == null ? l10n.newEvent : eventTitle(context, occurrence.event);
    return Semantics(
      container: true,
      button: true,
      liveRegion: true,
      label: '$title, ${spokenDate(context, block.start)}, '
          '${formatTime(context, block.start)} – ${formatTime(context, block.end)}',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: look?.background ?? scheme.primaryContainer,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: look == null ? scheme.primary : foreground, width: 1.5),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: _TileText(
            title: title,
            start: block.start,
            end: block.end,
            timeFirst: true,
            style: look?.text ??
                (size, {weight = FontWeight.w400}) =>
                    TextStyle(color: foreground, fontSize: size, fontWeight: weight),
          ),
        ),
      ),
    );
  }
}

class _NowIndicator extends ConsumerWidget {
  const _NowIndicator({required this.days, required this.columnWidth, required this.hourHeight});

  final List<DateTime> days;
  final double columnWidth;
  final double hourHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(currentMinuteProvider);
    final column = days.indexWhere((day) => isSameDay(day, now));
    if (column < 0) return const SizedBox.shrink();
    final top = (now.hour * 60 + now.minute) / 60 * hourHeight;
    final left = column * columnWidth;
    final color = Theme.of(context).colorScheme.nowIndicator;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: top - 1,
          left: left,
          width: columnWidth - 1,
          height: 2,
          child: ColoredBox(color: color),
        ),
        Positioned(
          top: top - 5,
          left: left - 5,
          width: 10,
          height: 10,
          child: DecoratedBox(decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        ),
      ],
    );
  }
}
