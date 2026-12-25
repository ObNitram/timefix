import '../../domain/models.dart';

/// Address of a CalDAV resource: a file (.ics) holding one event, or a series
/// with its modified occurrences.
typedef ResourceRef = ({String calendarId, String href});

/// The text of a resource, kept because it holds more than the app knows
/// (guests, attachments, time zone definitions…).
class StoredResource {
  const StoredResource({required this.ics, this.version, this.sentAs});

  final String ics;

  /// ETag given by the server or, while a change waits to be sent, a mark made
  /// up by this device. The events of the resource have it as `etag`, which
  /// tells whether what the user opened is still the current version.
  final String? version;

  /// Mark this same content had before the server accepted it: an event
  /// opened in the meantime is still up to date.
  final String? sentAs;

  bool isVersion(String? etag) => etag == version || (sentAs != null && etag == sentAs);
}

/// A change made on this device and not known to be on the server yet. The
/// new content is the stored resource itself, or nothing for a deletion.
class PendingChange {
  const PendingChange({
    this.id,
    required this.ref,
    required this.deleted,
    this.isNew = false,
    this.baseEtag,
    this.sent = const [],
    this.createdWith = const [],
    this.title = '',
    this.start,
    this.conflict = false,
    this.theirsDeleted = false,
    this.theirs,
    this.theirsEtag,
  });

  /// Order in which the changes were made. Given by the store.
  final int? id;
  final ResourceRef ref;
  final bool deleted;

  /// The server does not have the resource, as far as this device knows.
  final bool isNew;

  /// Version of the server the change was made on: the server refuses the
  /// change when it has another one.
  final String? baseEtag;

  /// Contents that may have reached the server although it never answered
  /// ([deletion] when it was asked to delete the resource). Finding one of
  /// them there is not a conflict. A content is there twice when it was sent
  /// more than once.
  final List<String> sent;

  /// Stands for "no resource" in [sent].
  static const deletion = '';

  /// New resources made by the same operation (end of a series cut in two,
  /// copy in another calendar). They are sent first, so that a failure in
  /// between never loses events, and removed if this change is given up.
  final List<ResourceRef> createdWith;

  /// Shown to the user when there is a conflict.
  final String title;
  final DateTime? start;

  /// The resource also changed on the server: the user must choose.
  final bool conflict;

  /// Version of the server in a conflict.
  final bool theirsDeleted;
  final String? theirs;
  final String? theirsEtag;

  /// A resource created on this device that the server surely never heard of.
  /// In a conflict, the server has it unless [theirsDeleted].
  bool get neverSent => isNew && sent.isEmpty && (!conflict || theirsDeleted);

  int timesSent(String content) => sent.where((s) => s == content).length;

  /// The same change made on the same version of the server.
  bool hasSameBase(PendingChange other) => isNew == other.isNew && baseEtag == other.baseEtag;

  PendingChange withId(int id) => _copy(id: id);
  PendingChange withSent(List<String> sent) => _copy(sent: sent);
  PendingChange withCreatedWith(Iterable<ResourceRef> refs) => _copy(createdWith: {...refs}.toList());

  PendingChange _copy({int? id, List<String>? sent, List<ResourceRef>? createdWith}) => PendingChange(
        id: id ?? this.id,
        ref: ref,
        deleted: deleted,
        isNew: isNew,
        baseEtag: baseEtag,
        sent: sent ?? this.sent,
        createdWith: createdWith ?? this.createdWith,
        title: title,
        start: start,
        conflict: conflict,
        theirsDeleted: theirsDeleted,
        theirs: theirs,
        theirsEtag: theirsEtag,
      );

  /// The same change made on another version of the server.
  PendingChange basedOn(String? etag, {required bool isNew}) => PendingChange(
        id: id,
        ref: ref,
        deleted: deleted,
        isNew: isNew,
        baseEtag: etag,
        createdWith: createdWith,
        title: title,
        start: start,
      );

  PendingChange inConflict({String? theirs, String? theirsEtag}) => PendingChange(
        id: id,
        ref: ref,
        deleted: deleted,
        isNew: isNew,
        baseEtag: baseEtag,
        createdWith: createdWith,
        title: title,
        start: start,
        conflict: true,
        theirsDeleted: theirs == null,
        theirs: theirs,
        theirsEtag: theirsEtag,
      );
}

/// Everything this device has about one resource.
class ResourceState {
  const ResourceState(this.ref, {this.resource, this.events = const [], this.pending});

  final ResourceRef ref;

  /// Null when the resource does not exist, or no longer.
  final StoredResource? resource;
  final List<CalendarEvent> events;
  final PendingChange? pending;

  /// The text to have on the server, or [PendingChange.deletion].
  String get content => resource?.ics ?? PendingChange.deletion;
}

/// Markers of the last complete download of a calendar, and the resources
/// written on the server by this device since then.
typedef SyncMarkers = ({String? ctag, String? syncToken, Set<String> sent});

/// Reads and writes on the resources of this device, all or nothing. See
/// `CalendarRepository.resourceTransaction`.
abstract class ResourceTransaction {
  Future<ResourceState> read(ResourceRef ref);

  /// Replaces all that is stored about these resources. A [PendingChange]
  /// keeps its place in the queue when it has an id.
  Future<void> write(Iterable<ResourceState> states);

  /// Version of each resource of a calendar, by href, including those whose
  /// text is not stored.
  Future<Map<String, String?>> versions(String calendarId);

  /// Resources of a calendar with a change waiting or in conflict.
  Future<Set<String>> pendingHrefs(String calendarId);

  /// Same as `CalendarRepository.pendingChanges`.
  Future<List<PendingChange>> pendingChanges();

  /// Null when the calendar no longer exists.
  Future<SyncMarkers?> markers(String calendarId);
  Future<void> setMarkers(String calendarId, SyncMarkers markers);
}
