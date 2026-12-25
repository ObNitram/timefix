import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../state/providers.dart';
import '../format.dart';

/// Name of the account or place a calendar belongs to.
String accountLabel(BuildContext context, CalendarSource source) => switch (source.type) {
      SourceType.local => context.l10n.sourceTypeLocal,
      SourceType.ical => context.l10n.sourceTypeIcal,
      SourceType.google => source.accountEmail ?? source.name,
      SourceType.caldav => source.name,
    };

/// Bottom sheet to choose one of [calendars], each with its account. With
/// [automatic], a first entry lets the app choose. The result is wrapped so
/// that "dismissed" can be told apart from "automatic".
Future<({String? calendarId})?> showCalendarPicker(
  BuildContext context, {
  required List<CalendarInfo> calendars,
  required String? selected,
  String? automatic,
}) =>
    showModalBottomSheet<({String? calendarId})>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: Consumer(
            builder: (context, ref, _) {
              final sources = ref.watch(sourcesByIdProvider);
              return ListView(
                shrinkWrap: true,
                children: [
                  if (automatic != null)
                    ListTile(
                      leading: const Icon(Icons.auto_awesome_outlined),
                      title: Text(automatic),
                      trailing: selected == null ? const Icon(Icons.check) : null,
                      onTap: () => Navigator.pop(context, (calendarId: null)),
                    ),
                  for (final c in calendars)
                    ListTile(
                      leading: CircleAvatar(radius: 10, backgroundColor: c.color),
                      title: Text(c.name),
                      subtitle: switch (sources[c.sourceId]) {
                        final source? => Text(accountLabel(context, source)),
                        null => null,
                      },
                      trailing: c.id == selected ? const Icon(Icons.check) : null,
                      onTap: () => Navigator.pop(context, (calendarId: c.id)),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
