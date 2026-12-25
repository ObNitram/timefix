import 'dart:async';
import 'dart:ui' show Color;

import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:uuid/uuid.dart';

import '../../core/colors.dart';
import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../domain/reminders.dart';
import '../caldav/caldav_client.dart';
import '../caldav/caldav_sync.dart';
import '../caldav/pending_changes.dart';
import '../calendar_repository.dart';
import '../credentials.dart';
import '../google/google_calendar_service.dart';
import '../google/google_mapper.dart';
import '../ical/ical_service.dart';

typedef CalDavClientFactory = CalDavClient Function(String username, String password);

CalDavClient _defaultCalDavClient(String username, String password) =>
    CalDavClient(username: username, password: password);

const _uuid = Uuid();

/// Result of a synchronisation run.
class SyncReport {
  SyncReport(this.errors);

  /// Source id → error message.
  final Map<String, String> errors;
  bool get hasErrors => errors.isNotEmpty;
}

/// Keeps the remote sources (iCal subscriptions, Google and CalDAV accounts)
/// and the local database the same, and manages the sources.
class SyncService {
  SyncService({
    required this.repository,
    required this.ical,
    required this.google,
    CredentialStore? credentials,
    CalDavClientFactory? caldavClientFactory,
    this.googlePastWindow = const Duration(days: 180),
    this.googleFutureWindow = const Duration(days: 730),
    this.now = DateTime.now,
    this.onChanged,
  })  : credentials = credentials ?? InMemoryCredentialStore(),
        caldavClientFactory = caldavClientFactory ?? _defaultCalDavClient;

  final CalendarRepository repository;
  final IcalService ical;
  final GoogleCalendarGateway google;
  final CredentialStore credentials;
  final CalDavClientFactory caldavClientFactory;

  /// Shared with the event writer, so that a change is sent only once.
  late final CalDavSync caldav =
      CalDavSync(repository: repository, connect: calDavClientFor, onLateAnswer: onChanged);

  /// Default reminders of each Google calendar (from the calendar list).
  final Map<String, List<Reminder>> _googleDefaults = {};

  /// Known default reminders of a Google calendar (null if not loaded yet).
  List<Reminder>? googleDefaults(String calendarId) => _googleDefaults[calendarId];

  /// Google events are fetched in `[now - past, now + future]`.
  final Duration googlePastWindow;
  final Duration googleFutureWindow;

  /// The current time.
  final DateTime Function() now;

  /// Called when a server that is slow to answer changes the data after the
  /// method that called it has returned.
  final void Function()? onChanged;

  /// Accounts created by a connection that is not finished, with the last
  /// attempt to connect to each: when an attempt is given up, it must not
  /// remove the account that the next one uses.
  final _connecting = <String, Object>{};

  // ---------------------------------------------------------------------------
  // Creating sources
  // ---------------------------------------------------------------------------

  /// Ensures a local source with one default calendar exists.
  Future<void> ensureLocalCalendar(String defaultName) async {
    final sources = await repository.getSources();
    if (sources.any((s) => s.type == SourceType.local)) return;
    const sourceId = 'local';
    await repository.upsertSource(
        CalendarSource(id: sourceId, type: SourceType.local, name: defaultName));
    await repository.upsertCalendar(CalendarInfo(
      id: 'local:default',
      sourceId: sourceId,
      name: defaultName,
      color: calendarPalette[6].color,
    ));
  }

  Future<CalendarInfo> addLocalCalendar(String name, Color color) async {
    final sources = await repository.getSources();
    var local = sources.where((s) => s.type == SourceType.local).firstOrNull;
    if (local == null) {
      local = const CalendarSource(id: 'local', type: SourceType.local, name: 'Local');
      await repository.upsertSource(local);
    }
    final cals = await repository.getCalendars();
    final cal = CalendarInfo(
      id: 'local:${_uuid.v4()}',
      sourceId: local.id,
      name: name,
      color: color,
      sortOrder: cals.length,
    );
    await repository.upsertCalendar(cal);
    return cal;
  }

  /// Subscribes to an iCal URL. Throws [IcalFetchException] if it cannot be
  /// downloaded or parsed; nothing is saved in that case.
  Future<CalendarSource> addIcalSubscription({
    required String url,
    String? name,
    required Color color,
  }) async {
    final normalized = IcalService.normalizeUrl(url).toString();
    final cal = await ical.fetch(normalized);
    final sourceId = 'ical:${_uuid.v4()}';
    final displayName = (name?.trim().isNotEmpty ?? false)
        ? name!.trim()
        : (cal.name ?? Uri.parse(normalized).host);
    final source = CalendarSource(
      id: sourceId,
      type: SourceType.ical,
      name: displayName,
      url: normalized,
      lastSyncedAt: DateTime.now(),
    );
    await repository.upsertSource(source);
    final calendarId = '$sourceId:main';
    final cals = await repository.getCalendars();
    await repository.upsertCalendar(CalendarInfo(
      id: calendarId,
      sourceId: sourceId,
      name: displayName,
      color: color,
      readOnly: true,
      sortOrder: cals.length,
    ));
    await repository.replaceEvents(calendarId, IcalService.toEvents(cal, calendarId));
    return source;
  }

  /// Signs in to Google and imports the account calendars. A single account
  /// is supported: signing in to another one would leave the first
  /// account's calendars synced with the wrong identity.
  Future<CalendarSource> addGoogleAccount() async {
    for (final s in await repository.getSources()) {
      if (s.type == SourceType.google) throw GoogleAccountLimitException(s.accountEmail ?? s.name);
    }
    final email = await google.signIn();
    final sourceId = 'google:$email';
    final source = CalendarSource(
      id: sourceId,
      type: SourceType.google,
      name: email,
      accountEmail: email,
    );
    await repository.upsertSource(source);
    await _syncGoogle(source, interactive: true);
    return (await repository.getSource(sourceId))!;
  }

  /// Connects to a CalDAV server, stores the password securely and imports
  /// the account's calendars. Nothing is saved if the connection fails, or if
  /// the user gives up in the meantime ([isCancelled]). An account that is
  /// already there only gets the new password.
  Future<CalendarSource> addCalDavAccount({
    required String serverUrl,
    required String username,
    required String password,
    bool Function()? isCancelled,
  }) async {
    void checkCancelled() {
      if (isCancelled?.call() ?? false) throw CalDavException('Cancelled');
    }

    final attempt = Object();
    final login = username.trim();
    final client = caldavClientFactory(login, password);
    try {
      final account = await client.discover(serverUrl);
      checkCancelled();
      final home = account.home.toString();
      final known = (await repository.getSources())
          .where((s) =>
              s.type == SourceType.caldav &&
              s.url == home &&
              s.username?.toLowerCase() == login.toLowerCase())
          .firstOrNull;
      final source = known ??
          CalendarSource(
            id: 'caldav:${_uuid.v4()}',
            type: SourceType.caldav,
            name: '$login@${account.home.host}',
            url: home,
            username: login,
          );
      if (known == null || _connecting.containsKey(source.id)) _connecting[source.id] = attempt;
      await credentials.write(CredentialStore.caldavPasswordKey(source.id), password);
      if (known == null) await repository.upsertSource(source);
      try {
        try {
          await _recordingErrors(source, () => _syncCalDav(source, client, calendars: account.calendars));
        } on PartialSyncException {
          // The account works; the error is shown next to it.
        }
        final stored = (await repository.getSource(source.id))!;
        checkCancelled();
        _connecting.remove(source.id);
        return stored;
      } catch (_) {
        if (_connecting[source.id] == attempt) {
          _connecting.remove(source.id);
          await removeSource(source);
        }
        rethrow;
      }
    } finally {
      client.close();
    }
  }

  /// Client for a CalDAV source, using the stored password. The caller closes
  /// it.
  Future<CalDavClient> calDavClientFor(CalendarSource source) async {
    final password = await credentials.read(CredentialStore.caldavPasswordKey(source.id));
    if (password == null || source.username == null) {
      throw CalDavAuthException();
    }
    return caldavClientFactory(source.username!, password);
  }

  Future<T> _withClient<T>(CalendarSource source, Future<T> Function(CalDavClient client) action,
      {String? password}) async {
    final client = password == null
        ? await calDavClientFor(source)
        : caldavClientFactory(source.username!, password);
    try {
      return await action(client);
    } finally {
      client.close();
    }
  }

  /// Replaces the stored password after checking it against the server.
  Future<void> updateCalDavPassword(CalendarSource source, String password) async {
    await _withClient(source, (client) => client.listCalendars(Uri.parse(source.url!)),
        password: password);
    await credentials.write(CredentialStore.caldavPasswordKey(source.id), password);
    await _syncAfterChange(source);
  }

  /// Creates a calendar on the CalDAV server (MKCALENDAR) and imports it.
  Future<void> createCalDavCalendar(CalendarSource source, String name, Color color) async {
    await _withClient(
        source, (client) => client.makeCalendar(Uri.parse(source.url!), _uuid.v4(), name, color));
    await _syncAfterChange(source);
  }

  /// Synchronises after a successful change on the server. A failure here is
  /// shown next to the account: it does not mean that the change failed.
  Future<void> _syncAfterChange(CalendarSource source) async {
    try {
      await syncSource(source);
    } catch (_) {}
  }

  /// Renames or recolors a calendar. For a CalDAV calendar the change is made
  /// on the server first; a color the server refuses (shared calendar) is kept
  /// on this device only.
  Future<void> updateCalendar(CalendarInfo cal, {String? name, Color? color}) async {
    final source = await repository.getSource(cal.sourceId);
    Color? remoteColor;
    if (source?.type == SourceType.caldav) {
      final url = Uri.parse(cal.remoteId!);
      await _withClient(source!, (client) async {
        if (name != null && name != cal.name) await client.renameCalendar(url, name);
        if (color == null) return;
        try {
          await client.recolorCalendar(url, color);
          remoteColor = color;
        } on CalDavException catch (e) {
          if (e is CalDavAuthException || isTemporaryError(e)) rethrow;
        }
      });
    }
    final current = await repository.getCalendar(cal.id);
    if (current == null) return;
    await repository
        .upsertCalendar(current.copyWith(name: name, color: color, remoteColor: remoteColor));
  }

  /// Deletes a calendar and its events, on the server too for a CalDAV
  /// calendar (for every device of the account).
  Future<void> deleteCalendar(CalendarInfo cal) async {
    final source = await repository.getSource(cal.sourceId);
    if (source?.type == SourceType.caldav) {
      await _withClient(source!, (client) => client.deleteCalendar(Uri.parse(cal.remoteId!)));
    }
    final released = await caldav.releaseCalendars({cal.id});
    await repository.deleteCalendar(cal.id);
    await _showAgain(released);
  }

  /// Downloads the events that `CalDavSync.releaseCalendars` gave back to
  /// [calendarIds]. Offline, the next synchronisation will.
  Future<void> _showAgain(Set<String> calendarIds) async {
    final sourceIds = {
      for (final c in await repository.getCalendars())
        if (calendarIds.contains(c.id)) c.sourceId
    };
    for (final s in await repository.getSources()) {
      if (!sourceIds.contains(s.id)) continue;
      final sync = _syncAfterChange(s);
      await sync.timeout(caldav.patience,
          onTimeout: () => unawaited(sync.whenComplete(() => onChanged?.call())));
    }
  }

  /// Whether the account's password can be changed from the app (TimeFix
  /// server only, CalDAV has no such request). False when the server cannot be
  /// reached.
  Future<bool> supportsPasswordChange(CalendarSource source) async {
    if (source.type != SourceType.caldav) return false;
    try {
      return await _withClient(source, (client) => client.canChangePassword(Uri.parse(source.url!)));
    } catch (e) {
      if (e is CalDavException || isNetworkError(e)) return false;
      rethrow;
    }
  }

  /// Changes the password of the account on the server, then the stored one.
  /// Throws [WrongPasswordException] or [PasswordRejectedException].
  Future<void> changeServerPassword(CalendarSource source,
      {required String current, required String next}) async {
    final home = Uri.parse(source.url!);
    try {
      await _withClient(source, (client) => client.changePassword(home, current: current, next: next));
    } catch (e) {
      if (!isNetworkError(e)) rethrow;
      // Only the answer may be lost: if the new password works, it is done.
      try {
        await _withClient(source, (client) => client.listCalendars(home), password: next);
      } catch (_) {
        throw e;
      }
    }
    await credentials.write(CredentialStore.caldavPasswordKey(source.id), next);
  }

  /// Changes made offline and not sent yet.
  Future<PendingChanges> pendingChanges() async {
    final changes = await repository.pendingChanges();
    if (changes.isEmpty) return const PendingChanges();
    final calendars = {for (final c in await repository.getCalendars()) c.id: c};
    final waiting = changes.where((c) => !c.conflict);
    final bySource = <String, int>{};
    for (final c in waiting) {
      final sourceId = calendars[c.ref.calendarId]?.sourceId;
      if (sourceId != null) bySource[sourceId] = (bySource[sourceId] ?? 0) + 1;
    }
    return PendingChanges(
      waiting: waiting.length,
      waitingBySource: bySource,
      conflicts: [
        for (final c in changes)
          if (c.conflict && calendars[c.ref.calendarId] != null)
            SyncConflict(
              id: c.id!,
              calendar: calendars[c.ref.calendarId]!,
              title: c.title,
              start: c.start,
              mineDeleted: c.deleted,
              theirsDeleted: c.theirsDeleted,
            ),
      ],
      eventIds: await repository.pendingEventIds(),
    );
  }

  /// Ends a conflict: sends this device's version ([keepMine]) or takes the
  /// server's.
  Future<void> resolveConflict(SyncConflict conflict, {required bool keepMine}) async {
    await caldav.resolve(conflict.id, keepMine: keepMine);
    final source = await repository.getSource(conflict.calendar.sourceId);
    if (source == null) return;
    try {
      await syncSource(source);
    } catch (e) {
      if (!isNetworkError(e)) rethrow; // Else sent when the server is back.
    }
  }

  Future<void> removeSource(CalendarSource source) async {
    if (source.type == SourceType.caldav) {
      await credentials.delete(CredentialStore.caldavPasswordKey(source.id));
    }
    if (source.type == SourceType.google) {
      try {
        await google.signOut();
      } catch (_) {}
    }
    final released = await caldav.releaseCalendars({
      for (final c in await repository.getCalendars())
        if (c.sourceId == source.id) c.id
    });
    await repository.deleteSource(source.id);
    await _showAgain(released);
  }

  // ---------------------------------------------------------------------------
  // Synchronisation
  // ---------------------------------------------------------------------------

  /// Synchronises every account. [interactive] when the user asked for it.
  Future<SyncReport> syncAll({bool interactive = false}) async {
    final errors = <String, String>{};
    for (final s in await repository.getSources()) {
      if (!s.isRemote) continue;
      if (!interactive && s.type == SourceType.caldav && s.lastError == CalDavAuthException.text) {
        // Trying a wrong password again and again would lock the account.
        errors[s.id] = s.lastError!;
        continue;
      }
      try {
        await syncSource(s, interactive: interactive);
      } catch (e) {
        errors[s.id] = e.toString();
      }
    }
    return SyncReport(errors);
  }

  Future<void> syncSource(CalendarSource source, {bool interactive = false}) =>
      _recordingErrors(source, () async {
        switch (source.type) {
          case SourceType.local:
            return;
          case SourceType.ical:
            await _syncIcal(source);
          case SourceType.google:
            await _syncGoogle(source, interactive: interactive);
          case SourceType.caldav:
            await _withClient(source, (client) => _syncCalDav(source, client));
        }
      });

  Future<void> _recordingErrors(CalendarSource source, Future<void> Function() sync) async {
    try {
      await sync();
    } catch (e) {
      // The user removed the account in the meantime: nothing to report.
      if (await repository.getSource(source.id) == null) return;
      await repository.recordSync(source.id, error: e.toString());
      rethrow;
    }
  }

  Future<void> _syncIcal(CalendarSource source) async {
    final cal = await ical.fetch(source.url!);
    final calendars = await repository.getCalendars();
    final calendarId = '${source.id}:main';
    if (!calendars.any((c) => c.id == calendarId)) {
      await repository.upsertCalendar(CalendarInfo(
        id: calendarId,
        sourceId: source.id,
        name: source.name,
        color: googleBlue,
        readOnly: true,
      ));
    }
    await repository.replaceEvents(calendarId, IcalService.toEvents(cal, calendarId));
    await repository.recordSync(source.id, at: DateTime.now());
  }

  Future<void> _syncCalDav(CalendarSource source, CalDavClient client,
      {List<CalDavCalendar>? calendars}) async {
    await caldav.syncAccount(source, client, calendars: calendars);
    await repository.recordSync(source.id, at: DateTime.now());
  }

  /// Downloads all the events of one CalDAV calendar again.
  Future<void> syncCalDavCalendar(CalendarInfo cal) => caldav.downloadAgain(cal);

  /// Refuses to go on when Google is signed in to another account than
  /// [source]'s (its calendars would be replaced by the other account's).
  Future<void> verifyGoogleAccount(CalendarSource source) async {
    final expected = source.accountEmail;
    if (expected == null) return;
    final actual = await google.currentAccount();
    if (actual != null && actual.toLowerCase() != expected.toLowerCase()) {
      throw GoogleAccountMismatchException(expected: expected, actual: actual);
    }
  }

  Future<void> _syncGoogle(CalendarSource source, {required bool interactive}) async {
    await verifyGoogleAccount(source);
    final entries = await google.listCalendars(interactive: interactive);
    // Listing may have signed in (interactive): check again before writing.
    await verifyGoogleAccount(source);
    final existing = {
      for (final c in await repository.getCalendars())
        if (c.sourceId == source.id) c.remoteId: c
    };
    final seen = <String>{};
    var order = 100;
    for (final entry in entries) {
      final remoteId = entry.id;
      if (remoteId == null || (entry.deleted ?? false)) continue;
      seen.add(remoteId);
      final old = existing[remoteId];
      final readOnly = !(entry.accessRole == 'owner' || entry.accessRole == 'writer');
      final remoteColor = entry.backgroundColor == null ? null : parseHexColor(entry.backgroundColor);
      // A color chosen on this device is kept until it changes on Google.
      final recolored = old?.remoteColor != null && remoteColor != old?.remoteColor;
      final cal = CalendarInfo(
        id: old?.id ?? '${source.id}:$remoteId',
        sourceId: source.id,
        remoteId: remoteId,
        name: entry.summaryOverride ?? entry.summary ?? remoteId,
        color: (recolored ? remoteColor : old?.color) ?? remoteColor ?? googleBlue,
        remoteColor: remoteColor,
        visible: old?.visible ?? (entry.selected ?? true),
        readOnly: readOnly,
        sortOrder: old?.sortOrder ?? (entry.primary == true ? 99 : order++),
      );
      await repository.upsertCalendar(cal);
      _googleDefaults[cal.id] = GoogleMapper.remindersFrom(entry.defaultReminders);
      await syncGoogleCalendar(cal, interactive: interactive);
    }
    for (final old in existing.values) {
      if (!seen.contains(old.remoteId)) await repository.deleteCalendar(old.id);
    }
    await repository.recordSync(source.id, at: DateTime.now());
  }

  /// Re-downloads the events of one Google calendar, from [googlePastWindow]
  /// before now to [googleFutureWindow] after. The events stored for other
  /// dates are kept: those that slid out of this period, and those created
  /// there with TimeFix.
  Future<void> syncGoogleCalendar(CalendarInfo cal, {bool interactive = false}) async {
    if (!_googleDefaults.containsKey(cal.id)) {
      // Needed to resolve events using the calendar's default reminders.
      for (final entry in await google.listCalendars(interactive: interactive)) {
        if (entry.id == cal.remoteId) {
          _googleDefaults[cal.id] = GoogleMapper.remindersFrom(entry.defaultReminders);
        }
      }
    }
    final defaults = _googleDefaults[cal.id] ?? const <Reminder>[];
    final source = await repository.getSource(cal.sourceId);
    if (source != null) await verifyGoogleAccount(source);
    final period = DateRange(now().subtract(googlePastWindow), now().add(googleFutureWindow));
    final events =
        await google.listEvents(cal.remoteId!, period.start, period.end, interactive: interactive);
    if (source != null) await verifyGoogleAccount(source);
    final mapped = [
      for (final e in events) ?GoogleMapper.fromGoogle(e, cal.id, calendarDefaults: defaults),
    ];
    await repository.replaceEvents(cal.id, mapped, within: period);
    await _refreshLaterGoogleEvents(cal, period.end, interactive: interactive);
  }

  /// Checks the events stored for a date after [end], one by one: there are
  /// few of them, and none is downloaded with the others.
  Future<void> _refreshLaterGoogleEvents(CalendarInfo cal, DateTime end,
      {required bool interactive}) async {
    final later = (await repository.eventsForRange(DateRange(end, DateTime(9999)), {cal.id}))
        .where((e) => e.remoteId != null && !e.start.isBefore(end));
    for (final e in later.take(20)) {
      CalendarEvent? current;
      try {
        current = GoogleMapper.fromGoogle(
            await google.getEvent(cal.remoteId!, e.remoteId!, interactive: interactive), cal.id,
            calendarDefaults: _googleDefaults[cal.id] ?? const []);
      } on gcal.DetailedApiRequestError catch (error) {
        if (error.status != 404 && error.status != 410) rethrow;
      }
      if (current == null || current.isRecurring) {
        await repository.deleteEvent(e.id);
      } else {
        await repository.upsertEvent(current);
      }
    }
  }
}
