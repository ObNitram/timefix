import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:uuid/uuid.dart';

import '../../core/async_lock.dart';
import '../../core/colors.dart';
import '../../core/time_zone.dart';
import '../../domain/models.dart';
import '../calendar_repository.dart';
import '../ical/ical_service.dart';
import '../ical/ics_parser.dart';
import 'caldav_client.dart';
import 'pending_changes.dart';
import 'resource_store.dart';

const _uuid = Uuid();

/// New content of one resource, or its deletion when [ics] is null.
class ResourceEdit {
  const ResourceEdit(this.ref, this.ics, {required this.from});

  final ResourceRef ref;
  final String? ics;

  /// Content the new one was made from; null for a new resource.
  final String? from;

  bool get isNew => from == null;
}

/// Some calendars of an account could not be synchronised, or some changes
/// were refused. The rest was synchronised.
class PartialSyncException implements Exception {
  PartialSyncException(this.messages);
  final List<String> messages;
  @override
  String toString() => messages.join('\n');
}

/// Keeps the CalDAV calendars of this device and of their servers the same.
///
/// A change is saved on the device first, with the ETag of the version it was
/// made on, then sent: it survives a lost connection, and the server refuses
/// it (HTTP 412) when the event was changed elsewhere in the meantime. The
/// download never touches a resource with a change waiting, nor one written
/// while it was running.
class CalDavSync {
  CalDavSync({required this.repository, required this.connect, this.onLateAnswer});

  final CalendarRepository repository;

  /// Client for an account, with its stored password.
  final Future<CalDavClient> Function(CalendarSource source) connect;

  /// Called when a change that [commit] reported as waiting was sent after all
  /// (or refused).
  final void Function()? onLateAnswer;

  /// Longest time an edit waits for the server: the change is already safe on
  /// this device.
  Duration patience = const Duration(seconds: 3);

  /// Calendars whose server is slower than that: the edits made meanwhile do
  /// not wait at all.
  final _slow = <String>{};

  /// Resources downloaded per request.
  static const _chunk = 50;

  /// By calendar: a change is sent once at a time, by the editor or by a
  /// synchronisation.
  final _sending = <String, AsyncLock>{};

  /// E-mail address of the owner of each calendar, when their login is one: it
  /// tells which guest of an event they are.
  final _owners = <String, Set<String>>{};

  // ---------------------------------------------------------------------------
  // Local copy
  // ---------------------------------------------------------------------------

  /// The events of a resource. The rows stored for it always come from here,
  /// whether it was downloaded or written by the app.
  List<CalendarEvent> readEvents(ResourceRef ref, String ics, String? version) {
    final parser = IcsParser(defaultLocation: deviceTimeZoneName == null ? null : deviceLocation);
    return [
      for (final e in IcalService.toEvents(parser.parse(ics), ref.calendarId,
          includeReminders: true, selfAddresses: _owners[ref.calendarId] ?? const {}))
        e.copyWith(href: ref.href, etag: version),
    ];
  }

  /// State of a resource that is the same here and on the server. One that
  /// cannot be read is stored without events, to be downloaded again only when
  /// it changes; [onUnreadable] tells.
  ResourceState _asOnServer(ResourceRef ref, CalDavObject? object, {void Function()? onUnreadable}) {
    if (object == null) return ResourceState(ref);
    var events = const <CalendarEvent>[];
    try {
      events = readEvents(ref, object.data, object.etag);
    } catch (_) {
      onUnreadable?.call();
    }
    return ResourceState(
      ref,
      resource: StoredResource(ics: object.data, version: object.etag),
      events: events,
    );
  }

  Future<ResourceState> _read(ResourceRef ref) async {
    await _loadOwner(ref.calendarId);
    return repository.resourceTransaction((txn) => txn.read(ref));
  }

  Future<void> _loadOwner(String calendarId) async {
    final cal = await repository.getCalendar(calendarId);
    final login = cal == null ? null : (await repository.getSource(cal.sourceId))?.username;
    _owners[calendarId] = {if (login != null && login.contains('@')) login};
  }

  /// Text and events of the resource of [event], which the user opened some
  /// time ago. Throws [CalDavConflictException] when it changed since: what
  /// the user saw is no longer what would be modified.
  Future<ResourceState> open(CalendarEvent event) async {
    final href = event.href;
    if (href == null) throw CalDavException('Missing resource URL');
    final ref = (calendarId: event.calendarId, href: href);
    var state = await _read(ref);
    if (state.resource == null && state.pending == null && state.events.isNotEmpty) {
      // Stored by a version of the app that did not keep the text.
      final object = await _withClient(ref.calendarId, (client) => client.get(Uri.parse(href)));
      state = _asOnServer(ref, object);
      await _writeUnlessPending([state]);
    }
    final resource = state.resource;
    if (resource == null || !resource.isVersion(event.etag)) throw CalDavConflictException();
    return state;
  }

  /// Checks with the server that [event] is still what the user opened,
  /// before copying it to a place where the copy could not be undone.
  Future<void> verifyUnchanged(CalendarEvent event) async {
    final state = await open(event);
    if (state.pending != null) return;
    final object =
        await _withClient(event.calendarId, (client) => client.get(Uri.parse(state.ref.href)));
    if (object != null && object.etag == state.resource!.version) return;
    await _writeUnlessPending([_asOnServer(state.ref, object)]);
    throw CalDavConflictException();
  }

  Future<void> _writeUnlessPending(List<ResourceState> states) =>
      repository.resourceTransaction((txn) async {
        for (final s in states) {
          if ((await txn.read(s.ref)).pending == null) await txn.write([s]);
        }
      });

  Future<T> _withClient<T>(String calendarId, Future<T> Function(CalDavClient client) action) async {
    final client = await connect(await _sourceOf(calendarId));
    try {
      return await action(client);
    } finally {
      client.close();
    }
  }

  Future<CalendarSource> _sourceOf(String calendarId) async {
    final cal = await repository.getCalendar(calendarId);
    final source = cal == null ? null : await repository.getSource(cal.sourceId);
    if (source == null) throw StateError('Unknown calendar $calendarId');
    return source;
  }

  /// Forgets how far the calendar was synchronised: the next one compares all
  /// its resources with the server.
  static Future<void> _compareAllNextTime(ResourceTransaction txn, String calendarId) async {
    final markers = await txn.markers(calendarId);
    if (markers?.ctag == null) return;
    await txn.setMarkers(calendarId, (ctag: '', syncToken: null, sent: markers!.sent));
  }

  // ---------------------------------------------------------------------------
  // Changes made on this device
  // ---------------------------------------------------------------------------

  /// Saves the edits of one operation on the device, then sends them in
  /// order: new resources first, then at most one change of an existing one.
  ///
  /// Throws [CalDavConflictException] when the event was changed elsewhere, or
  /// the error of the server when it refuses the change: the operation is then
  /// undone as a whole, and this device has the current version. After
  /// [patience], the operation goes on alone and follows the rules of
  /// [sendPending].
  Future<SaveOutcome> commit(List<ResourceEdit> edits) async {
    final version = 'local:${_uuid.v4()}';
    final previous = await repository.resourceTransaction((txn) async {
      final created = [
        for (final e in edits)
          if (e.isNew) e.ref
      ];
      final states = [for (final e in edits) await txn.read(e.ref)];
      for (final (i, e) in edits.indexed) {
        // Downloaded or edited since the new content was computed.
        if (!e.isNew && states[i].resource?.ics != e.from) throw CalDavConflictException();
      }
      for (final (i, e) in edits.indexed) {
        if (states[i].pending case final pending? when e.ics == null && pending.isNew) {
          await _replaceInQueue(txn, pending, created);
        }
      }
      await txn.write([
        for (final (i, e) in edits.indexed)
          _edited(states[i], e.ics, version, createdWith: e.isNew ? const [] : created),
      ]);
      return states;
    });
    final calendars = {for (final e in edits) e.ref.calendarId};
    if (calendars.any(_slow.contains)) return SaveOutcome.savedOffline;
    final attempt = _Attempt();
    final sending = previous.any((s) => s.pending != null)
        ? _sendQueued([for (final e in edits) e.ref])
        : _sendNow(edits, previous, version, attempt);
    return sending.timeout(patience, onTimeout: () {
      // The user has to know, even a bit later.
      if (attempt.undoing) return sending;
      attempt.late = true;
      unawaited(_finishLater(sending, calendars));
      return SaveOutcome.savedOffline;
    });
  }

  /// Waits for the end of [sending], which the user does not wait for.
  Future<void> _finishLater(Future<SaveOutcome> sending, Set<String> calendars) async {
    _slow.addAll(calendars);
    try {
      final outcome = await sending;
      _slow.removeAll(calendars);
      // The edits made meanwhile.
      if (outcome == SaveOutcome.saved) await _sendWaiting(calendars);
    } catch (_) {
      // The change stays in the queue.
    } finally {
      _slow.removeAll(calendars);
      onLateAnswer?.call();
    }
  }

  /// Sends [edits], which nothing in the queue depends on.
  Future<SaveOutcome> _sendNow(List<ResourceEdit> edits, List<ResourceState> previous, String version,
      _Attempt attempt) async {
    final clients = <String, CalDavClient>{};
    try {
      for (final (i, edit) in edits.indexed) {
        final source = await _sourceOf(edit.ref.calendarId);
        final ({_Sent result, CalDavObject? theirs}) answer;
        try {
          answer = await _send(clients[source.id] ??= await connect(source), edit.ref);
        } on CalDavAuthException catch (e) {
          await repository.recordSync(source.id, error: '$e');
          return SaveOutcome.savedOffline;
        } catch (e) {
          if (attempt.late || isNetworkError(e) || isTemporaryError(e)) return SaveOutcome.savedOffline;
          attempt.undoing = true;
          await _undo(edits, previous, version, i, clients);
          rethrow;
        }
        switch (answer.result) {
          case _Sent.done:
            break;
          case _Sent.kept:
            return SaveOutcome.savedOffline;
          case _Sent.conflict when attempt.late:
            await _keepConflict(edit.ref, answer.theirs);
            return SaveOutcome.savedOffline;
          case _Sent.conflict:
            attempt.undoing = true;
            await _undo(edits, previous, version, i, clients, serverState: _asOnServer(edit.ref, answer.theirs));
            throw CalDavConflictException();
        }
      }
    } finally {
      for (final c in clients.values) {
        c.close();
      }
    }
    return SaveOutcome.saved;
  }

  /// Sends changes added to others that were waiting: in the order of the
  /// queue, and not undone, since they hold work saved earlier. An error is
  /// reported by the next synchronisation.
  Future<SaveOutcome> _sendQueued(List<ResourceRef> refs) async {
    await _sendWaiting({for (final ref in refs) ref.calendarId});
    final waiting = {for (final c in await repository.pendingChanges()) c.ref};
    return refs.any(waiting.contains) ? SaveOutcome.savedOffline : SaveOutcome.saved;
  }

  Future<void> _sendWaiting(Set<String> calendarIds) async {
    for (final id in calendarIds) {
      try {
        await _withClient(id, (client) => sendPending({id}, client, (_, _) {}));
      } on CalDavAuthException catch (e) {
        await repository.recordSync((await _sourceOf(id)).id, error: '$e');
      } catch (e) {
        if (!isNetworkError(e)) rethrow;
      }
    }
  }

  /// Deletes a resource that [commit] has just created.
  Future<void> discard(ResourceRef ref) async {
    final resource = (await _read(ref)).resource;
    if (resource != null) await commit([ResourceEdit(ref, null, from: resource.ics)]);
  }

  /// [old] once changed by [ics]. A resource that already had a change
  /// waiting keeps a single one, made on the same version of the server.
  ResourceState _edited(ResourceState old, String? ics, String version,
      {List<ResourceRef> createdWith = const []}) {
    final ref = old.ref;
    final pending = old.pending;
    if (ics == null && (pending?.neverSent ?? false)) return ResourceState(ref);
    final events = ics == null ? const <CalendarEvent>[] : readEvents(ref, ics, version);
    final shown = events.isEmpty ? old.events : events;
    final main = shown.where((e) => e.recurrenceId == null).firstOrNull ?? shown.firstOrNull;
    return ResourceState(
      ref,
      resource: ics == null ? null : StoredResource(ics: ics, version: version),
      events: events,
      pending: PendingChange(
        id: pending?.id,
        ref: ref,
        deleted: ics == null,
        isNew: pending?.isNew ?? old.resource == null,
        baseEtag: pending == null ? old.resource?.version : pending.baseEtag,
        sent: pending?.sent ?? const [],
        createdWith: {...?pending?.createdWith, ...createdWith}.toList(),
        title: main?.title ?? pending?.title ?? '',
        start: main?.start ?? pending?.start,
        conflict: pending?.conflict ?? false,
        theirsDeleted: pending?.theirsDeleted ?? false,
        theirs: pending?.theirs,
        theirsEtag: pending?.theirsEtag,
      ),
    );
  }

  /// Cancels an operation whose edit number [failed] was refused.
  Future<void> _undo(List<ResourceEdit> edits, List<ResourceState> previous, String version, int failed,
      Map<String, CalDavClient> clients, {ResourceState? serverState}) async {
    final alreadySent = <ResourceRef>[];
    await repository.resourceTransaction((txn) async {
      for (final (i, edit) in edits.indexed) {
        final now = await txn.read(edit.ref);
        // Changed once more in the meantime: that change is still to send.
        if (now.resource != null && !now.resource!.isVersion(version)) continue;
        if (i < failed) {
          alreadySent.add(edit.ref);
          await txn.write([_deletionOf(now)]);
        } else {
          await txn.write([i == failed && serverState != null ? serverState : previous[i]]);
          await _compareAllNextTime(txn, edit.ref.calendarId);
        }
      }
    });
    for (final ref in alreadySent) {
      try {
        await _send(clients[(await _sourceOf(ref.calendarId)).id]!, ref);
      } catch (_) {
        // It stays in the queue.
      }
    }
  }

  /// [state] once its resource is deleted, here and later on the server.
  ResourceState _deletionOf(ResourceState state) => _edited(state, null, '');

  /// Sends the change waiting for [ref]. Network and server errors are thrown;
  /// the change is then still waiting.
  Future<({_Sent result, CalDavObject? theirs})> _send(CalDavClient client, ResourceRef ref) =>
      (_sending[ref.calendarId] ??= AsyncLock()).run(() async {
        await _loadOwner(ref.calendarId);
        // Read and marked as sent at once: an event deleted in between would be
        // created on the server.
        final state = await repository.resourceTransaction((txn) async {
          final state = await txn.read(ref);
          await _changePendingIn(
              txn,
              ref,
              (p) => p.conflict || p.timesSent(state.content) > 1
                  ? p
                  : p.withSent([...p.sent, state.content]));
          return state;
        });
        final pending = state.pending;
        if (pending == null) return (result: _Sent.done, theirs: null);
        if (pending.conflict) return (result: _Sent.kept, theirs: null);
        try {
          return await _sendContent(client, state);
        } catch (e) {
          // Only this time: an earlier attempt with the same content may have
          // arrived.
          if (wasNeverSent(e)) {
            await _changePending(ref, (p) => p.withSent([...p.sent]..remove(state.content)));
          }
          rethrow;
        }
      });

  Future<void> _changePending(ResourceRef ref, PendingChange Function(PendingChange pending) change) =>
      repository.resourceTransaction((txn) => _changePendingIn(txn, ref, change));

  static Future<void> _changePendingIn(ResourceTransaction txn, ResourceRef ref,
      PendingChange Function(PendingChange pending) change) async {
    final state = await txn.read(ref);
    if (state.pending case final pending?) {
      await txn.write([
        ResourceState(ref, resource: state.resource, events: state.events, pending: change(pending)),
      ]);
    }
  }

  /// The new resource [gone] is deleted before the server confirmed it. What
  /// waited for it now waits for the resources its events went to: [by], and
  /// those it was already waiting for.
  static Future<void> _replaceInQueue(
      ResourceTransaction txn, PendingChange gone, List<ResourceRef> by) async {
    for (final other in await txn.pendingChanges()) {
      if (!other.createdWith.contains(gone.ref)) continue;
      await _changePendingIn(
          txn,
          other.ref,
          (p) => p.withCreatedWith([
                // Maybe on the server: still one of its copies.
                ...p.createdWith.where((r) => r != gone.ref || !gone.neverSent),
                ...gone.createdWith,
                ...by,
              ]));
    }
  }

  /// Sends the content of [state]. Its `pending.sent` tells what the earlier
  /// attempts may have done.
  Future<({_Sent result, CalDavObject? theirs})> _sendContent(CalDavClient client, ResourceState state) async {
    final url = Uri.parse(state.ref.href);
    final ics = state.resource?.ics;
    final pending = state.pending!;

    // The change still waiting. Null when it was sent in the meantime: the
    // background refresh and the app may do it at the same time.
    Future<PendingChange?> stillWaiting() async {
      final now = (await _read(state.ref)).pending;
      return now != null && now.hasSameBase(pending) ? now : null;
    }

    // The server refused, and has [theirs] ([same] when that is what it was
    // sent).
    Future<({_Sent result, CalDavObject? theirs})> refused(CalDavObject? theirs, {required bool same}) async {
      if (await stillWaiting() case final now?) {
        // The same change made by someone else is fine, except for an event
        // moved or cut: its other half, already sent, would now exist twice.
        final isOurs = same &&
            (pending.isNew || pending.createdWith.isEmpty || now.timesSent(state.content) > 1);
        if (!isOurs) {
          // An earlier attempt without an answer may be part of [theirs]: what
          // it took out would then only exist in the copies. They are kept
          // whatever the user chooses: twice is better than never.
          if (pending.sent.any((s) => s != PendingChange.deletion)) {
            await _changePending(state.ref, (p) => p.withCreatedWith(const []));
          }
          return (result: _Sent.conflict, theirs: theirs);
        }
        await _accepted(state, theirs, etag: theirs?.etag);
      }
      return (result: _Sent.done, theirs: null);
    }

    var isNew = pending.isNew;
    var base = pending.baseEtag;
    for (var attempt = 0;; attempt++) {
      try {
        if (ics != null) {
          // Without a known ETag, at least never create it again.
          final etag = await client.put(url, ics, create: isNew, ifMatch: base ?? '*');
          // No ETag: the server may have changed the content.
          await _accepted(state, etag == null ? await client.get(url) : null, etag: etag);
          return (result: _Sent.done, theirs: null);
        }
        if (!isNew) {
          if (!await client.delete(url, ifMatch: base)) return await refused(null, same: true);
          await _accepted(state, null);
          return (result: _Sent.done, theirs: null);
        }
        // Deleted before the answer to its creation: is it on the server?
      } on CalDavConflictException {
        // Changed elsewhere, or by an earlier attempt that got no answer.
      }
      final theirs = await client.get(url);
      if (ics == null || theirs == null ? ics == null && theirs == null : _sameEvents(theirs.data, ics)) {
        return refused(theirs, same: true);
      }
      final ours = theirs == null ? isNew : pending.sent.any((s) => _sameText(s, theirs.data));
      if (!ours || attempt >= 2 || await stillWaiting() == null) return refused(theirs, same: false);
      isNew = theirs == null;
      base = theirs?.etag;
    }
  }

  /// The server has the content of [sent] (as [stored], when it differs).
  Future<void> _accepted(ResourceState sent, CalDavObject? stored, {String? etag}) =>
      repository.resourceTransaction((txn) async {
        final ref = sent.ref;
        final now = await txn.read(ref);
        final pending = now.pending;
        final markers = await txn.markers(ref.calendarId);
        if (markers == null) return; // The account was removed.
        await txn.setMarkers(ref.calendarId,
            (ctag: markers.ctag, syncToken: markers.syncToken, sent: {...markers.sent, ref.href}));
        ResourceState accepted() => _asOnServer(
            ref,
            CalDavObject(
              url: Uri.parse(ref.href),
              etag: etag ?? stored?.etag,
              data: stored?.data ?? sent.content,
            ));
        if (pending == null) {
          // Sent and then deleted by the app, while the background refresh was
          // creating it again (or the reverse).
          if (now.resource == null && sent.resource != null) {
            await txn.write([_deletionOf(accepted())]);
          }
          return;
        }
        final version = sent.resource?.version;
        if (now.resource?.version != version) {
          // Changed again meanwhile: that change now applies to this version.
          // Unless it was already sent too (by the background refresh or by
          // the app), and this answer comes late.
          if (!pending.hasSameBase(sent.pending!)) return;
          await txn.write([
            ResourceState(ref,
                resource: now.resource,
                events: now.events,
                pending: pending
                    .basedOn(etag ?? stored?.etag, isNew: sent.resource == null)
                    .withSent([...pending.sent.where((s) => s != sent.content)])
                    // The copies of the accepted change belong to it.
                    .withCreatedWith(
                        pending.createdWith.where((r) => !sent.pending!.createdWith.contains(r)))),
          ]);
          return;
        }
        if (now.resource == null) {
          await txn.write([ResourceState(ref)]);
          return;
        }
        final result = accepted();
        await txn.write([
          ResourceState(
            ref,
            resource: StoredResource(
                ics: result.resource!.ics, version: result.resource!.version, sentAs: version),
            events: result.events,
          ),
        ]);
      });

  Future<void> _keepConflict(ResourceRef ref, CalDavObject? theirs) =>
      _changePending(ref, (p) => p.inConflict(theirs: theirs?.data, theirsEtag: theirs?.etag));

  static List<String> _lines(String ics) =>
      [for (final l in IcsParser.unfold(ics)) if (l.trim().isNotEmpty) l.trimRight()];

  static bool _sameText(String a, String b) => listEquals(_lines(a), _lines(b));

  /// Whether two contents show the same events (some servers rewrite what
  /// they receive).
  bool _sameEvents(String a, String b) {
    if (_sameText(a, b)) return true;
    List<String> describe(String ics) => [
          for (final e in readEvents((calendarId: '', href: ''), ics, null))
            [
              e.id, e.title, e.location, e.description, e.start.toUtc(), e.end.toUtc(), e.allDay, //
              e.timeZone, e.rrule, e.recurrenceId?.toUtc(), e.color,
              ([for (final d in e.exdates) '${d.toUtc()}']..sort()),
              ([for (final d in e.rdates) '${d.toUtc()}']..sort()),
              [for (final r in e.reminders) '${r.minutesBefore} ${r.type.name}'],
            ].join('\n'),
        ]..sort();
    try {
      return listEquals(describe(a), describe(b));
    } catch (_) {
      return false;
    }
  }

  /// Sends the changes waiting in [calendarIds]. A change that cannot be sent
  /// is given to [onError] and does not hold back the others; losing the
  /// connection or a wrong password stops everything.
  Future<void> sendPending(
      Set<String> calendarIds, CalDavClient client, void Function(PendingChange change, Object error) onError) async {
    final all = await repository.pendingChanges();
    // Not on their server yet, maybe the one of another account: what depends
    // on them has to wait.
    final missing = {
      for (final c in all)
        if (c.isNew && !c.deleted) c.ref
    };
    final waiting = [
      for (final c in all)
        if (!c.conflict && calendarIds.contains(c.ref.calendarId)) c
    ];
    for (var progress = true; progress;) {
      progress = false;
      for (final change in waiting.toList()) {
        if (change.createdWith.any(missing.contains)) continue;
        waiting.remove(change);
        progress = true;
        try {
          final answer = await _send(client, change.ref);
          if (answer.result == _Sent.done) missing.remove(change.ref);
          if (answer.result == _Sent.conflict) await _keepConflict(change.ref, answer.theirs);
        } catch (e) {
          if (e is CalDavAuthException || isNetworkError(e)) rethrow;
          onError(change, e);
          // Not an answer of the server, or one that may change.
          if (e is! CalDavException || isTemporaryError(e)) continue;
          // A refusal will not change by itself: the user must decide.
          try {
            await _keepConflict(change.ref, await client.get(Uri.parse(change.ref.href)));
          } on CalDavAuthException {
            rethrow;
          } on CalDavException {
            // Not readable either: it stays in the queue.
          }
        }
      }
    }
  }

  /// Ends the conflict of the change [id]: this device's version will replace
  /// the server's, or the server's is taken and the whole operation the change
  /// was part of is given up. The next synchronisation sends the result.
  Future<void> resolve(int id, {required bool keepMine}) async {
    final change = (await repository.pendingChanges()).where((c) => c.id == id).firstOrNull;
    if (change == null) return;
    final ref = change.ref;
    CalDavObject? theirs;
    try {
      theirs = await _withClient(ref.calendarId, (client) => client.get(Uri.parse(ref.href)));
    } catch (e) {
      if (!isNetworkError(e) && !isTemporaryError(e)) rethrow;
      // Offline: the version seen when the conflict was found.
      final known = (await _read(ref)).pending;
      if (known?.theirs case final data?) {
        theirs = CalDavObject(url: Uri.parse(ref.href), etag: known!.theirsEtag, data: data);
      }
    }
    await (keepMine ? _insist(ref, theirs) : _giveUp(change, theirs));
  }

  Future<void> _insist(ResourceRef ref, CalDavObject? theirs) =>
      repository.resourceTransaction((txn) async {
        final state = await txn.read(ref);
        final pending = state.pending;
        if (pending == null) return;
        await txn.write([
          pending.deleted && theirs == null
              ? ResourceState(ref)
              : ResourceState(ref,
                  resource: state.resource,
                  events: state.events,
                  pending: pending.basedOn(theirs?.etag, isNew: theirs == null)),
        ]);
      });

  Future<void> _giveUp(PendingChange change, CalDavObject? theirs) =>
      repository.resourceTransaction((txn) async {
        await txn.write([_asOnServer(change.ref, theirs)]);
        // [theirs] may be old when offline, and what waits is not downloaded.
        await _compareAllNextTime(txn, change.ref.calendarId);
        await _deleteCopies(txn, change.createdWith);
        // The server has the new resource: its events did move there.
        if (theirs == null) await _restoreSources(txn, {change.ref});
      });

  /// To call before [calendarIds] are removed from this device. An event moved
  /// from another calendar to one of them and not sent yet would be deleted
  /// everywhere: the move is given up. Returns the calendars that must be
  /// synchronised to show these events again.
  Future<Set<String>> releaseCalendars(Set<String> calendarIds) =>
      repository.resourceTransaction((txn) async => _restoreSources(txn, {
            for (final c in await txn.pendingChanges())
              if (calendarIds.contains(c.ref.calendarId) && c.isNew && !c.deleted) c.ref,
          }));

  /// Deletes the new resources [refs], made by an operation that is given up,
  /// and those made from them. Returns all of them.
  Future<List<ResourceRef>> _deleteCopies(ResourceTransaction txn, Iterable<ResourceRef> refs) async {
    final copies = [...refs];
    for (var i = 0; i < copies.length; i++) {
      final state = await txn.read(copies[i]);
      // A copy may have been moved or cut in turn.
      copies.addAll(state.pending?.createdWith ?? const []);
      if (state.resource != null) await txn.write([_deletionOf(state)]);
      await _compareAllNextTime(txn, copies[i].calendarId);
    }
    return copies;
  }

  /// The new resources [gone] will never be sent. The events moved or cut to
  /// make them are given back: they are again where they were before, or where
  /// the server has them. Returns the calendars to synchronise.
  Future<Set<String>> _restoreSources(ResourceTransaction txn, Set<ResourceRef> gone) async {
    final all = await txn.pendingChanges();
    List<ResourceRef> sourcesOf(ResourceRef ref) => [
          for (final c in all)
            if (c.createdWith.contains(ref)) c.ref,
        ];
    final unsent = {
      for (final c in all)
        if (c.isNew && !c.deleted) c.ref,
    };
    final calendars = <String>{};
    final toGiveBack = [...gone];
    final done = {...gone};
    for (var i = 0; i < toGiveBack.length; i++) {
      for (final ref in sourcesOf(toGiveBack[i])) {
        if (!done.add(ref)) continue;
        final state = await txn.read(ref);
        final source = state.pending;
        if (source == null) continue;
        final others = source.createdWith.where((r) => !gone.contains(r)).toList();
        final lastSent = source.sent.where((s) => s != PendingChange.deletion).lastOrNull;
        if (source.isNew && lastSent != null) {
          // Maybe on the server, as it was sent: before the copy was made, since
          // a resource waits for its copies.
          final whole = _edited(state, lastSent, 'local:${_uuid.v4()}');
          await txn.write([
            ResourceState(ref,
                resource: whole.resource, events: whole.events, pending: whole.pending!.withCreatedWith(const [])),
          ]);
        } else if (source.isNew && sourcesOf(ref).isNotEmpty) {
          // Itself a copy, never sent: its own source is given back instead.
          if (state.resource != null) await txn.write([_deletionOf(state)]);
          toGiveBack.add(ref);
          continue;
        } else if (source.isNew && !source.deleted) {
          // Only known on this device: what is left of it is still to send.
          await _changePendingIn(txn, ref, (p) => p.withCreatedWith(others));
          continue;
        } else {
          await txn.write([ResourceState(ref, events: state.events)]);
          await _compareAllNextTime(txn, ref.calendarId);
        }
        calendars.add(ref.calendarId);
        // Its other copies hold events that are now there twice. After an
        // attempt without an answer, this is only sure for the unsent ones.
        // They are not given back too, in whatever order they are found.
        done.addAll(await _deleteCopies(
            txn, source.isNew || source.sent.isNotEmpty ? others.where(unsent.contains) : others));
      }
    }
    return calendars;
  }

  // ---------------------------------------------------------------------------
  // Changes made elsewhere
  // ---------------------------------------------------------------------------

  /// Synchronises an account: sends the changes waiting, then downloads what
  /// changed. [calendars] is the list of the server when already known.
  /// Throws [PartialSyncException] when only a part of it failed.
  Future<void> syncAccount(CalendarSource source, CalDavClient client,
      {List<CalDavCalendar>? calendars}) async {
    final existing = {
      for (final c in await repository.getCalendars())
        if (c.sourceId == source.id) c.remoteId: c
    };
    final messages = <String>[];
    void report(String name, Object error) => messages.add('$name: $error');

    await sendPending({for (final c in existing.values) c.id}, client, (c, e) => report(c.title, e));
    calendars ??= await client.listCalendars(Uri.parse(source.url!));
    final seen = <String>{};
    var order = 200;
    for (final remote in calendars) {
      final remoteId = remote.url.toString();
      seen.add(remoteId);
      final cal = await repository.saveServerCalendar(CalendarInfo(
        id: existing[remoteId]?.id ?? '${source.id}:$remoteId',
        sourceId: source.id,
        remoteId: remoteId,
        name: remote.displayName,
        color: remote.color ?? calendarPalette[6].color,
        remoteColor: remote.color,
        readOnly: remote.readOnly,
        sortOrder: order++,
      ));
      if (cal == null) return; // The account was removed in the meantime.
      try {
        await _download(cal.id, remote, client, (e) => report(cal.name, e));
      } catch (e) {
        // These would fail the same way for the next calendars.
        if (e is CalDavAuthException || isNetworkError(e)) rethrow;
        report(cal.name, e);
      }
    }
    // A calendar deleted on the server stays while the user has not decided
    // what to do with the changes made here.
    final undecided = {for (final c in await repository.pendingChanges()) c.ref.calendarId};
    for (final old in existing.values) {
      if (!seen.contains(old.remoteId) && !undecided.contains(old.id)) {
        await repository.deleteCalendar(old.id);
      }
    }
    if (messages.isNotEmpty) throw PartialSyncException(messages);
  }

  /// Downloads all the events of one calendar again.
  Future<void> downloadAgain(CalendarInfo cal) => _withClient(cal.id, (client) async {
        final remote = await client.calendar(Uri.parse(cal.remoteId!));
        if (remote == null) throw CalDavException('Not a calendar: ${cal.remoteId}');
        await _download(cal.id, remote, client, (e) => throw PartialSyncException(['${cal.name}: $e']),
            all: true);
      });

  /// Downloads the resources of a calendar that changed since the last time,
  /// or [all] of them.
  Future<void> _download(String calendarId, CalDavCalendar remote, CalDavClient client,
      void Function(Object error) onError, {bool all = false}) async {
    await _loadOwner(calendarId);
    // Again when an event changed here during the download, or when another
    // download ended first (the background refresh and the app).
    for (var attempt = 0; attempt < 3; attempt++) {
      final (stored, known, waiting) = await repository.resourceTransaction((txn) async => (
            await txn.markers(calendarId),
            await txn.versions(calendarId),
            await txn.pendingHrefs(calendarId),
          ));
      if (stored == null) return;
      final markers = all ? (ctag: null, syncToken: null, sent: const <String>{}) : stored;
      final unchanged = remote.ctag != null
          ? remote.ctag == markers.ctag
          : remote.syncToken != null && remote.syncToken == markers.syncToken;
      if (unchanged && markers.sent.isEmpty) return;
      final delta = await _delta(remote, markers, known, client);

      var unreadable = 0;
      final states = <ResourceState>[];
      final removed = {...delta.removed};
      for (final o in delta.objects) {
        final ref = (calendarId: calendarId, href: delta.hrefs[_key(o.url)] ?? o.url.toString());
        if (!o.data.toUpperCase().contains('BEGIN:VEVENT')) {
          removed.add(ref.href); // A task, in a calendar that holds both.
          continue;
        }
        states.add(_asOnServer(ref, o, onUnreadable: () => unreadable++));
      }

      final complete = await repository.resourceTransaction((txn) async {
        final latest = await txn.markers(calendarId);
        if (latest == null) return true;
        if (latest.ctag != stored.ctag || latest.syncToken != stored.syncToken) return false;
        final current = await txn.versions(calendarId);
        final pending = await txn.pendingHrefs(calendarId);
        final sentMeanwhile = {
          ...latest.sent.difference(stored.sent),
          ...waiting.difference(pending), // May have been sent before too.
        };
        var complete = true;
        bool untouched(ResourceState next) {
          final href = next.ref.href;
          if (pending.contains(href)) return false; // Compared when it is sent.
          final now = current[href];
          // Deleted here meanwhile: the server gave it before that.
          final gone = !current.containsKey(href) && sentMeanwhile.contains(href);
          if (!gone && now == known[href] && current.containsKey(href) == known.containsKey(href)) {
            return true;
          }
          if (current.containsKey(href) ? now != next.resource?.version : next.resource != null) {
            complete = false;
          }
          return false;
        }

        await txn.write([
          for (final href in removed) ResourceState((calendarId: calendarId, href: href)),
          ...states,
        ].where(untouched));
        if (complete) {
          await txn.setMarkers(
              calendarId,
              delta.errors.isEmpty
                  ? (ctag: remote.ctag ?? '', syncToken: delta.syncToken, sent: sentMeanwhile)
                  : (ctag: '', syncToken: null, sent: sentMeanwhile));
        }
        return complete;
      });
      if (complete) {
        if (unreadable > 0) onError(CalDavException('unreadable events: $unreadable'));
        delta.errors.forEach(onError);
        return;
      }
    }
  }

  /// What to change in the copy of a calendar, whose resources are [known]
  /// (href and version).
  Future<_Delta> _delta(CalDavCalendar remote, SyncMarkers markers, Map<String, String?> known,
      CalDavClient client) async {
    final delta = _Delta({for (final h in known.keys) _key(Uri.parse(h)): h}, remote.syncToken);

    Future<bool> everything() async {
      final List<CalDavObject> objects;
      try {
        objects = await client.fetchEvents(remote.url);
      } on CalDavAuthException {
        rethrow;
      } on CalDavException {
        return false; // One event may be enough to make the server fail.
      }
      delta
        ..objects.addAll(objects.where((o) => o.url.host == remote.url.host))
        ..keepOnly(delta.objects.map((o) => o.url));
      return true;
    }

    if (markers.ctag == null && await everything()) return delta;

    bool changed(Uri url, String? etag) {
      final href = delta.hrefs[_key(url)];
      return href == null || etag == null || known[href] != etag;
    }

    final token = markers.syncToken;
    if (token != null && remote.syncToken != null) {
      final changes = await client.changesSince(remote.url, token);
      final reported = {
        for (final u in [...?changes?.etags.keys, ...?changes?.removed]) _key(u)
      };
      // When a change sent by this device is not reported, the server lost it
      // (restored from a backup): the token is not reliable.
      if (changes != null && markers.sent.every((href) => reported.contains(_key(Uri.parse(href))))) {
        delta
          ..syncToken = changes.syncToken
          ..removed.addAll({for (final u in changes.removed) ?delta.hrefs[_key(u)]});
        await _fetch(remote.url, client, delta, [
          for (final e in changes.etags.entries)
            if (changed(e.key, e.value)) e.key
        ]);
        return delta;
      }
    }

    final etags = await client.listEtags(remote.url);
    final toFetch = [
      for (final e in etags.entries)
        if (changed(e.key, e.value)) e.key
    ];
    // One large request is cheaper than many small ones.
    if (markers.ctag != null &&
        toFetch.length > _chunk &&
        toFetch.length * 2 > etags.length &&
        await everything()) {
      return delta;
    }
    delta.keepOnly(etags.keys);
    await _fetch(remote.url, client, delta, toFetch);
    return delta;
  }

  static Future<void> _fetch(Uri calendar, CalDavClient client, _Delta delta, List<Uri> urls) async {
    // When the server fails because of one resource of a group, finds it and
    // downloads the others.
    Future<void> fetch(List<Uri> group) async {
      try {
        delta.objects.addAll(await client.multiget(calendar, group));
      } on CalDavAuthException {
        rethrow;
      } on CalDavException catch (e) {
        if (group.length == 1) {
          delta.errors.add(e);
          return;
        }
        final half = group.length ~/ 2;
        await fetch(group.sublist(0, half));
        await fetch(group.sublist(half));
      }
    }

    for (var i = 0; i < urls.length; i += _chunk) {
      final group = urls.sublist(i, math.min(i + _chunk, urls.length));
      final failed = delta.errors.length;
      await fetch(group);
      // Not a matter of one resource.
      if (delta.errors.length - failed == group.length) throw delta.errors.last;
    }
  }

  /// A server may write the same address in several ways (`%40` or `@`).
  static String _key(Uri url) {
    try {
      return '${url.host}/${url.pathSegments.join('/')}';
    } catch (_) {
      return url.toString(); // Not valid UTF-8 once decoded.
    }
  }
}

/// What to change in the local copy of a calendar.
class _Delta {
  _Delta(this.hrefs, this.syncToken);

  /// Stored spelling of the addresses, by [CalDavSync._key].
  final Map<String, String> hrefs;
  final List<CalDavObject> objects = [];
  final Set<String> removed = {};

  /// Resources the server could not send.
  final List<CalDavException> errors = [];
  String? syncToken;

  void keepOnly(Iterable<Uri> listed) {
    final keys = {for (final u in listed) CalDavSync._key(u)};
    removed.addAll({for (final e in hrefs.entries) if (!keys.contains(e.key)) e.value});
  }
}

/// An operation being sent while the user waits.
class _Attempt {
  /// The user was told that the change is saved on this device: a refusal now
  /// has to be shown as a conflict.
  bool late = false;

  /// It was refused, and is being undone.
  bool undoing = false;
}

enum _Sent {
  /// The server has the change.
  done,

  /// The resource was changed elsewhere.
  conflict,

  /// The user already has to decide about this one.
  kept,
}
