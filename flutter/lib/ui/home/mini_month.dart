import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/date_utils.dart';
import '../../state/clock.dart';
import '../../state/providers.dart';
import '../../state/settings.dart';
import '../format.dart';
import '../theme.dart';
import '../widgets/event_look.dart';

/// Compact month calendar: under the app bar when the title is tapped, or
/// beside the view on wide screens. Follows [selected] from month to month.
class MiniMonthPicker extends ConsumerStatefulWidget {
  const MiniMonthPicker({super.key, required this.selected, required this.onSelected});

  final DateTime selected;
  final ValueChanged<DateTime> onSelected;

  @override
  ConsumerState<MiniMonthPicker> createState() => _MiniMonthPickerState();
}

class _MiniMonthPickerState extends ConsumerState<MiniMonthPicker> {
  static const _base = 10000;
  late final DateTime _anchor = startOfMonth(widget.selected);
  late final PageController _controller = PageController(initialPage: _base);

  @override
  void didUpdateWidget(MiniMonthPicker old) {
    super.didUpdateWidget(old);
    final month = widget.selected;
    if (isSameMonth(month, old.selected)) return;
    final page = _base + (month.year - _anchor.year) * 12 + month.month - _anchor.month;
    if (page != _controller.page?.round()) _controller.jumpToPage(page);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final firstWeekday = resolveFirstWeekday(context, ref.watch(settingsProvider));
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: SizedBox(
        height: 252,
        child: PageView.builder(
          controller: _controller,
          itemBuilder: (context, page) => _MiniMonth(
            month: DateTime(_anchor.year, _anchor.month + page - _base, 1),
            firstWeekday: firstWeekday,
            selected: widget.selected,
            onSelected: widget.onSelected,
          ),
        ),
      ),
    );
  }
}

class _MiniMonth extends ConsumerWidget {
  const _MiniMonth({
    required this.month,
    required this.firstWeekday,
    required this.selected,
    required this.onSelected,
  });

  final DateTime month;
  final int firstWeekday;
  final DateTime selected;
  final ValueChanged<DateTime> onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final start = monthGridStart(month, firstWeekday);
    final rows = monthGridRows(month, firstWeekday);
    final occurrences =
        ref.watch(occurrencesProvider(DateRange(start, addDays(start, rows * 7)))).value ??
            const [];
    final busyDays = <DateTime>{};
    for (final o in occurrences) {
      var d = dateOnly(o.start);
      final last = o.end.isAfter(o.start)
          ? dateOnly(o.end.subtract(const Duration(microseconds: 1)))
          : d;
      while (!d.isAfter(last)) {
        busyDays.add(d);
        d = addDays(d, 1);
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              capitalize(DateFormat.yMMMM(context.localeName).format(month)),
              style: TextStyle(fontWeight: FontWeight.w500, color: scheme.onSurface),
            ),
          ),
          ExcludeSemantics(
            child: Row(
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Center(
                      child: Text(
                        DateFormat.EEEEE(context.localeName).format(addDays(start, i)).toUpperCase(),
                        style: TextStyle(fontSize: 11, color: scheme.mutedText),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          for (var r = 0; r < rows; r++)
            Expanded(
              child: Row(
                children: [
                  for (var c = 0; c < 7; c++)
                    Expanded(
                      child: _MiniDay(
                        day: addDays(start, r * 7 + c),
                        month: month,
                        selected: selected,
                        busy: busyDays.contains(addDays(start, r * 7 + c)),
                        onSelected: onSelected,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MiniDay extends ConsumerWidget {
  const _MiniDay({
    required this.day,
    required this.month,
    required this.selected,
    required this.busy,
    required this.onSelected,
  });

  final DateTime day;
  final DateTime month;
  final DateTime selected;

  /// Has events.
  final bool busy;
  final ValueChanged<DateTime> onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final isToday = day == ref.watch(todayProvider);
    final isSelected = day == selected;
    final date = spokenDate(context, day);
    return Semantics(
      container: true,
      button: true,
      selected: isSelected,
      label: isToday ? context.l10n.todayWithDate(date) : date,
      onTap: () => onSelected(day),
      excludeSemantics: true,
      child: InkResponse(
        radius: 22,
        onTap: () => onSelected(day),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isToday ? scheme.primary : (isSelected ? scheme.primaryContainer : null),
              ),
              child: Text(
                '${day.day}',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 12,
                  color: isToday
                      ? scheme.onPrimary
                      : isSelected
                          ? scheme.onPrimaryContainer
                          : isSameMonth(day, month)
                              ? scheme.onSurface
                              : scheme.fadedText,
                ),
              ),
            ),
            if (busy && !isToday)
              Positioned(
                bottom: 1,
                child: Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(color: scheme.mutedText, shape: BoxShape.circle),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
