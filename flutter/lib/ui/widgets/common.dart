import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/colors.dart';
import '../../domain/models.dart';
import '../errors.dart';
import '../format.dart';
import '../theme.dart';
import 'event_look.dart';

/// Closes the screen of [context], and only this one: another screen may be
/// above it (an alarm that rings), or the user may have just left it.
void closeScreen<T>(BuildContext context, [T? result]) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  final navigator = Navigator.of(context);
  route.isCurrent ? navigator.pop(result) : navigator.removeRoute(route, result);
}

/// "Mar", "Tue": without the period of the French abbreviations.
String shortWeekday(BuildContext context, DateTime day) =>
    capitalize(DateFormat.E(context.localeName).format(day).replaceAll('.', ''));

/// Day number, in a filled circle when it is today. Grows with the system's
/// font size; the digits always fit.
class DayNumber extends StatelessWidget {
  const DayNumber({
    super.key,
    required this.day,
    required this.isToday,
    this.size = 32,
    this.fontSize = 18,
    this.muted = false,
  });

  final int day;
  final bool isToday;
  final double size;
  final double fontSize;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final extent = MediaQuery.textScalerOf(context).scale(size);
    return Container(
      width: extent,
      height: extent,
      alignment: Alignment.center,
      decoration: isToday
          ? BoxDecoration(color: scheme.primary, shape: BoxShape.circle)
          : null,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          '$day',
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: isToday ? FontWeight.w600 : FontWeight.w400,
            color: isToday
                ? scheme.onPrimary
                : (muted ? scheme.fadedText : scheme.onSurface),
          ),
        ),
      ),
    );
  }
}

/// Rounded colored card used by the schedule view and the search results.
class EventCard extends ConsumerWidget {
  const EventCard({super.key, required this.occurrence, this.day, this.onTap});

  final EventOccurrence occurrence;

  /// The day the card is listed under, for events of several days.
  final DateTime? day;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = EventLook.watch(context, ref, occurrence);
    final timeLabel = occurrence.allDay ? null : formatOccurrenceTime(context, occurrence, day: day);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        container: true,
        button: onTap != null,
        label: eventSemanticLabel(context, ref, occurrence, day: day),
        onTap: onTap,
        excludeSemantics: true,
        child: Material(
          color: look.background,
          shape: look.shape(BorderRadius.circular(12)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 40),
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          eventTitleOn(context, occurrence, day),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: look.text(14, weight: FontWeight.w500),
                        ),
                        if (timeLabel != null)
                          Text(
                            timeLabel,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: look.text(12),
                          ),
                      ],
                    ),
                  ),
                  if (look.pending) NotSyncedMark(color: look.foreground, size: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet listing the colors of the palette, Google Calendar style.
/// A [selected] color that is not one of them (chosen in another app) comes
/// first. Returns the chosen color, or `null` when [allowDefault] and "default"
/// is selected. The sheet result is wrapped so that "dismissed" can be told
/// apart from "default".
Future<({Color? color})?> showColorPickerSheet(
  BuildContext context, {
  Color? selected,
  bool allowDefault = false,
  Color? defaultColor,
}) {
  return showModalBottomSheet<({Color? color})>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) {
      Widget tile(Color? c, String label) {
        final isSelected = c == null ? selected == null : selected == c;
        return ListTile(
          leading: Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: c ?? defaultColor ?? googleBlue,
              shape: BoxShape.circle,
            ),
          ),
          title: Text(label),
          trailing: isSelected ? const Icon(Icons.check) : null,
          onTap: () => Navigator.pop(context, (color: c)),
        );
      }

      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: ListView(
            shrinkWrap: true,
            children: [
              if (allowDefault) tile(null, context.l10n.defaultColor),
              if (selected != null && paletteColorOf(selected) == null)
                tile(selected, colorLabel(context, selected)),
              for (final p in pickerPalette) tile(p.color, colorLabel(context, p.color)),
            ],
          ),
        ),
      );
    },
  );
}

/// Small horizontal swatch row (used in forms). The swatches are smaller than
/// their touch area.
class ColorSwatchRow extends StatelessWidget {
  const ColorSwatchRow({super.key, required this.selected, required this.onSelected});

  final Color selected;
  final ValueChanged<Color> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      children: [
        for (final color in [
          if (paletteColorOf(selected) == null) selected,
          for (final p in pickerPalette) p.color,
        ])
          Semantics(
            label: colorLabel(context, color),
            selected: color == selected,
            button: true,
            child: InkResponse(
              onTap: () => onSelected(color),
              radius: 24,
              child: SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: Center(
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                    child: color == selected
                        ? Icon(Icons.check, color: onColor(color), size: 20)
                        : null,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  String? message,
  required String confirmLabel,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: message == null ? null : Text(message),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel)),
        TextButton(
            onPressed: () => Navigator.pop(context, true), child: Text(confirmLabel)),
      ],
    ),
  );
  return result ?? false;
}

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Calls [action] and shows errors in a snackbar.
Future<bool> runGuarded(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } catch (e) {
    if (context.mounted) showSnack(context, describeError(context, e));
    return false;
  }
}
