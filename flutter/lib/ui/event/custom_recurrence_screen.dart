import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../domain/recurrence.dart';
import '../../domain/recurrence_form.dart';
import '../../domain/wall_clock.dart';
import '../format.dart';
import '../theme.dart';

/// Builds any usual recurrence: every N days, weeks, months or years, on
/// chosen days, with an end. Closes with the rule (its UNTIL is a date), or
/// with nothing when the user goes back.
class CustomRecurrenceScreen extends StatefulWidget {
  const CustomRecurrenceScreen({super.key, required this.start, required this.firstWeekday, this.rule});

  /// Wall-clock start of the event.
  final DateTime start;

  /// First day of the week ([DateTime.monday]..[DateTime.sunday]).
  final int firstWeekday;

  /// Current rule of the event.
  final String? rule;

  @override
  State<CustomRecurrenceScreen> createState() => _CustomRecurrenceScreenState();
}

class _CustomRecurrenceScreenState extends State<CustomRecurrenceScreen> {
  late final RecurrenceForm? _current =
      widget.rule == null ? null : RecurrenceForm.fromRule(widget.rule!, widget.start, allDay: true);
  late RecurrenceForm _form =
      _current ?? RecurrenceForm.initial(widget.start, weekStart: widget.firstWeekday);
  late final _interval = TextEditingController(text: '${_form.interval}');
  late final _count = TextEditingController(text: '${_form.count}');

  /// The end date and the number of times follow the unit until they are
  /// chosen.
  late bool _untilChosen = _form.end == RecurrenceEnd.onDate;
  late bool _countChosen = _form.end == RecurrenceEnd.afterCount;

  @override
  void dispose() {
    _interval.dispose();
    _count.dispose();
    super.dispose();
  }

  static int? _number(TextEditingController c) {
    final n = int.tryParse(c.text);
    return n == null || n < 1 ? null : n;
  }

  bool get _valid =>
      _number(_interval) != null &&
      _form.weekdays.isNotEmpty &&
      (_form.end != RecurrenceEnd.afterCount || _number(_count) != null);

  void _setUnit(RecurrenceUnit unit) => setState(() {
        _form = _form.copyWith(
          unit: unit,
          until: _untilChosen ? null : RecurrenceForm.defaultUntil(unit, widget.start),
        );
        if (!_countChosen) _count.text = '${RecurrenceForm.defaultCount(unit)}';
      });

  void _done() {
    final form = _form.copyWith(
      interval: _number(_interval),
      count: _number(_count),
    );
    // Untouched: the rule stays exactly as it was written.
    final rule = form == _current ? widget.rule! : form.toRule(widget.start, allDay: true);
    Navigator.pop(context, rule);
  }

  Future<void> _pickUntil() async {
    final first = localDay(widget.start);
    final current = localDay(_form.until);
    final picked = await showDatePicker(
      context: context,
      initialDate: current.isBefore(first) ? first : current,
      firstDate: first,
      lastDate: DateTime(2200),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _untilChosen = true;
      _form = _form.copyWith(end: RecurrenceEnd.onDate, until: wallDay(picked));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final titleStyle = TextStyle(fontWeight: FontWeight.w500, color: scheme.mutedText);
    final interval = _number(_interval) ?? 1;
    final every = l10n.repeatEvery(_form.unit.name);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: l10n.close,
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context),
        ),
        titleSpacing: 0,
        title: FittedBox(fit: BoxFit.scaleDown, child: Text(l10n.customRecurrenceTitle)),
        actions: [
          TextButton(onPressed: _valid ? _done : null, child: Text(l10n.done)),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (widget.rule != null && _current == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: Text(
                l10n.customRecurrenceReplaces(describeRule(l10n, widget.rule!, widget.start, allDay: true)),
                style: TextStyle(color: scheme.mutedText),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
            child: Text(every, style: titleStyle),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              children: [
                _NumberField(
                  controller: _interval,
                  label: every,
                  onChanged: () => setState(() {}),
                ),
                const SizedBox(width: 16),
                DropdownButton<RecurrenceUnit>(
                  value: _form.unit,
                  onChanged: (u) => _setUnit(u!),
                  items: [
                    for (final u in RecurrenceUnit.values)
                      DropdownMenuItem(value: u, child: Text(_unitLabel(context, u, interval))),
                  ],
                ),
              ],
            ),
          ),
          if (_form.unit == RecurrenceUnit.week) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
              child: Text(l10n.repeatOnTitle, style: titleStyle),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Wrap(
                spacing: 4,
                children: [
                  for (var i = 0; i < 7; i++)
                    _DayToggle(
                      weekday: (widget.firstWeekday - 1 + i) % 7 + 1,
                      selected: _form.weekdays.contains((widget.firstWeekday - 1 + i) % 7 + 1),
                      onTap: (day) => setState(() {
                        final days = {..._form.weekdays};
                        if (!days.remove(day)) days.add(day);
                        _form = _form.copyWith(weekdays: days);
                      }),
                    ),
                ],
              ),
            ),
          ],
          if (_form.unit == RecurrenceUnit.month)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
              child: DropdownButton<MonthlyDay>(
                isExpanded: true,
                value: _form.monthly,
                onChanged: (m) => setState(() => _form = _form.copyWith(monthly: m)),
                items: [
                  for (final m in {...monthlyChoices(widget.start), _form.monthly})
                    DropdownMenuItem(value: m, child: Text(_monthlyLabel(context, m))),
                ],
              ),
            ),
          const SizedBox(height: 24),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
            child: Text(l10n.repeatEnds, style: titleStyle),
          ),
          RadioGroup<RecurrenceEnd>(
            groupValue: _form.end,
            onChanged: (e) => setState(() => _form = _form.copyWith(end: e)),
            child: Column(
              children: [
                RadioListTile(value: RecurrenceEnd.never, title: Text(l10n.repeatEndsNever)),
                RadioListTile(
                  value: RecurrenceEnd.onDate,
                  title: Row(
                    children: [
                      Flexible(child: Text(l10n.repeatEndsOn)),
                      const SizedBox(width: 12),
                      OutlinedButton(
                        onPressed: _pickUntil,
                        child: Text(DateFormat.yMMMd(context.localeName).format(_form.until)),
                      ),
                    ],
                  ),
                ),
                RadioListTile(
                  value: RecurrenceEnd.afterCount,
                  title: Row(
                    children: [
                      Flexible(child: Text(l10n.repeatEndsAfter)),
                      const SizedBox(width: 12),
                      _NumberField(
                        controller: _count,
                        label: l10n.repeatEndsAfter,
                        onChanged: () => setState(() {
                          _countChosen = true;
                          _form = _form.copyWith(end: RecurrenceEnd.afterCount);
                        }),
                      ),
                      const SizedBox(width: 12),
                      Flexible(child: Text(l10n.repeatOccurrences(_number(_count) ?? 1))),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _unitLabel(BuildContext context, RecurrenceUnit unit, int count) => switch (unit) {
        RecurrenceUnit.day => context.l10n.repeatUnitDays(count),
        RecurrenceUnit.week => context.l10n.repeatUnitWeeks(count),
        RecurrenceUnit.month => context.l10n.repeatUnitMonths(count),
        RecurrenceUnit.year => context.l10n.repeatUnitYears(count),
      };

  /// "Every month on the third Tuesday".
  String _monthlyLabel(BuildContext context, MonthlyDay monthly) => describeRule(
        context.l10n,
        _form
            .copyWith(unit: RecurrenceUnit.month, interval: 1, monthly: monthly, end: RecurrenceEnd.never)
            .toRule(widget.start, allDay: true),
        widget.start,
      );
}

class _NumberField extends StatelessWidget {
  const _NumberField({required this.controller, required this.label, required this.onChanged});

  final TextEditingController controller;
  final String label;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 64,
        child: Semantics(
          label: label,
          child: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
            decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
            onChanged: (_) => onChanged(),
          ),
        ),
      );
}

/// Round button with the first letter of a day.
class _DayToggle extends StatelessWidget {
  const _DayToggle({required this.weekday, required this.selected, required this.onTap});

  final int weekday;
  final bool selected;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 2023-01-01 is a Sunday.
    final day = DateTime(2023, 1, 1 + weekday);
    return Semantics(
      button: true,
      selected: selected,
      label: DateFormat.EEEE(context.localeName).format(day),
      excludeSemantics: true,
      onTap: () => onTap(weekday),
      child: InkResponse(
        key: ValueKey(weekdayCode(day)),
        onTap: () => onTap(weekday),
        radius: 24,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: CircleAvatar(
            radius: 20,
            backgroundColor: selected ? scheme.primary : scheme.surfaceContainerHighest,
            foregroundColor: selected ? scheme.onPrimary : scheme.onSurface,
            child: Text(
              DateFormat('EEEEE', context.localeName).format(day).toUpperCase(),
              textScaler: TextScaler.noScaling,
            ),
          ),
        ),
      ),
    );
  }
}
