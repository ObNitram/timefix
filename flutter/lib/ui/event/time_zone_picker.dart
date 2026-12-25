import 'package:flutter/material.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../core/text.dart';
import '../../core/time_zone.dart';
import '../../domain/wall_clock.dart';
import '../format.dart';
import '../theme.dart';

/// Searchable list of time zones. Closes with the chosen name, null inside
/// the record for the device's zone.
class TimeZonePicker extends StatefulWidget {
  const TimeZonePicker({super.key, required this.selected, required this.at});

  final String? selected;

  /// Wall-clock time used to show the offsets (they change with the season).
  final DateTime at;

  @override
  State<TimeZonePicker> createState() => _TimeZonePickerState();
}

class _TimeZonePickerState extends State<TimeZonePicker> {
  /// The database also holds old aliases ("US/Eastern", "Etc/GMT+5").
  static const _regions = {
    'Africa', 'America', 'Antarctica', 'Asia', 'Atlantic', 'Australia', 'Europe', 'Indian', 'Pacific', //
  };

  late final List<({String name, String search})> _zones = [
    for (final name in tz.timeZoneDatabase.locations.keys)
      if (_regions.contains(name.split('/').first)) (name: name, search: foldForSearch(name.replaceAll('_', ' '))),
  ]..sort((a, b) => zoneCity(a.name).compareTo(zoneCity(b.name)));

  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = Theme.of(context).colorScheme.mutedText;
    final query = foldForSearch(_query.trim());
    final found = [
      for (final z in _zones)
        if (z.search.contains(query)) z.name,
    ];
    // Without a search, the zones in use come first.
    final first = query.isEmpty ? {null, ?widget.selected} : const <String?>{};
    final names = [...first, ...found];

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          autofocus: true,
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(hintText: l10n.timeZoneSearch, border: InputBorder.none),
        ),
      ),
      body: names.isEmpty
          ? Center(child: Text(l10n.noResults, style: TextStyle(color: muted)))
          : ListView.builder(
              itemCount: names.length,
              itemBuilder: (context, i) {
                final name = names[i];
                return ListTile(
                  title: Text(name == null ? deviceZoneLabel(context) : zoneCity(name)),
                  subtitle: Text([
                    if (name == null) l10n.timeZoneDevice else if (name.contains('/')) name.split('/').first,
                    formatZoneOffset(widget.at, zoneNamed(name)),
                  ].join(' · ')),
                  trailing: name == widget.selected && i < first.length ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(context, (zone: name == deviceTimeZoneName ? null : name)),
                );
              },
            ),
    );
  }
}

/// Name of the device's time zone, when it is known.
String deviceZoneLabel(BuildContext context) => switch (deviceTimeZoneName) {
      final name? => zoneCity(name),
      null => context.l10n.timeZoneDevice,
    };
