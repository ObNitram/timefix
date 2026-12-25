import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/date_utils.dart';
import '../../../domain/models.dart';
import '../../format.dart';
import '../../layout/lane_layout.dart';
import '../../navigation.dart';
import '../../theme.dart';
import '../../widgets/event_look.dart';

/// All-day events above the hourly grid. Always there, even empty: a tap on a
/// free place creates an all-day event.
class AllDayArea extends StatelessWidget {
  const AllDayArea({
    super.key,
    required this.firstDay,
    required this.dayCount,
    required this.gutter,
    required this.occurrences,
    required this.maxHeight,
    required this.expanded,
    required this.onToggle,
    this.leading,
  });

  final DateTime firstDay;
  final int dayCount;
  final double gutter;
  final List<EventOccurrence> occurrences;

  /// Taller contents scroll.
  final double maxHeight;
  final bool expanded;
  final VoidCallback onToggle;

  /// Shown at the left of the events, above the hours.
  final Widget? leading;

  static const _laneGap = 2.0;
  static const _collapsedLanes = 3;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final laneHeight = (MediaQuery.textScalerOf(context).scale(12) * 1.25 + 6).ceilToDouble();
    final layout = layoutLanes(firstDay, dayCount, occurrences);
    final collapsible = layout.laneCount > _collapsedLanes;
    final maxLanes = expanded || !collapsible ? layout.laneCount : _collapsedLanes;
    final clip = layout.clip(maxLanes);
    // Next to a date there is room for two lanes anyway.
    final height = math.max(maxLanes, leading == null ? 1 : 2) * (laneHeight + _laneGap);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: gutter,
          child: Column(
            children: [
              ?leading,
              if (collapsible)
                IconButton(
                  tooltip: expanded ? l10n.showLessAllDay : l10n.showMoreAllDay,
                  iconSize: 20,
                  onPressed: onToggle,
                  icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
                ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(top: leading == null ? 0 : 6),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                primary: false,
                child: SizedBox(
                  height: height,
                  child: LayoutBuilder(builder: (context, constraints) {
                    final colW = constraints.maxWidth / dayCount;
                    return Stack(
                      children: [
                        for (var d = 0; d < dayCount; d++)
                          Positioned(
                            top: 0,
                            bottom: 0,
                            left: d * colW,
                            width: colW,
                            child: _FreeDay(day: addDays(firstDay, d)),
                          ),
                        for (final item in clip.visible)
                          Positioned(
                            top: item.lane * (laneHeight + _laneGap),
                            left: item.firstDay * colW + 1,
                            width: item.span * colW - 3,
                            height: laneHeight,
                            child: _AllDayChip(item: item, day: addDays(firstDay, item.firstDay)),
                          ),
                        for (var d = 0; d < dayCount; d++)
                          if (clip.hiddenPerDay[d] > 0)
                            Positioned(
                              top: (maxLanes - 1) * (laneHeight + _laneGap),
                              left: d * colW + 1,
                              width: colW - 3,
                              height: laneHeight,
                              child: _MoreEvents(count: clip.hiddenPerDay[d], onTap: onToggle),
                            ),
                      ],
                    );
                  }),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The free part of a day of the area.
class _FreeDay extends StatelessWidget {
  const _FreeDay({required this.day});
  final DateTime day;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: context.l10n.createAllDayEventOn(spokenDate(context, day)),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => openEventEditor(context, start: day, allDay: true),
        ),
      );
}

class _MoreEvents extends StatelessWidget {
  const _MoreEvents({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        // The button of the gutter says it once for all the days.
        child: InkWell(
          onTap: onTap,
          child: Center(
            child: Text(
              context.l10n.moreEvents(count),
              maxLines: 1,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: Theme.of(context).colorScheme.mutedText,
              ),
            ),
          ),
        ),
      );
}

class _AllDayChip extends ConsumerWidget {
  const _AllDayChip({required this.item, required this.day});

  final LaneItem item;

  /// First day of the chip on this page.
  final DateTime day;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = item.occurrence;
    final look = EventLook.watch(context, ref, o);
    void open() => openEventDetails(context, o);
    return Semantics(
      container: true,
      button: true,
      label: eventSemanticLabel(context, ref, o, day: day),
      onTap: open,
      excludeSemantics: true,
      child: Material(
        color: look.background,
        shape: look.shape(barRadius(item, 6)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    eventTitle(context, o.event),
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    softWrap: false,
                    style: look.text(12, weight: FontWeight.w500),
                  ),
                ),
                if (look.pending) NotSyncedMark(color: look.foreground),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
