import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:xml/xml.dart';

class FakeCalendar {
  FakeCalendar(this.name, {this.color = '#039BE5', this.readOnly = false});
  String name;
  String? color;
  bool readOnly;
  int revision = 1;

  /// By resource path.
  final Map<String, ({String etag, String ics})> objects = {};

  /// Revision of the last change of each resource, removed ones included.
  final Map<String, int> changes = {};

  /// Sync tokens of older revisions are refused.
  int oldestRevision = 0;
}

/// In-memory CalDAV server enforcing `If-Match` / `If-None-Match`, so that the
/// CalDAV code of the app is covered by tests that always run. [intercept]
/// simulates failures.
class FakeCalDavServer {
  FakeCalDavServer({
    this.host = 'https://cal.test',
    this.user = 'bob',
    this.password = 'pw',
    this.syncCollection = false,
    this.accountApi = false,
  });

  final String host;
  final String user;
  String password;

  /// Supports the sync-collection report (RFC 6578).
  final bool syncCollection;

  /// Largest number of changes in one sync-collection answer.
  int syncPage = 1000;

  /// Has the account API of a TimeFix server (`/api/me`).
  final bool accountApi;

  String get homePath => '/dav/calendars/$user/';
  String get homeUrl => '$host$homePath';

  /// By collection path, e.g. `/dav/calendars/bob/work/`.
  final Map<String, FakeCalendar> calendars = {};

  /// Every request received, as `METHOD /path`.
  final List<String> log = [];
  final List<http.Request> requests = [];

  /// Called before each request. May throw (network failure: the server does
  /// nothing), or return a response to send instead of the normal one.
  FutureOr<http.Response?> Function(http.Request request)? intercept;

  /// Called after each request was applied. May throw: the change is done on
  /// the server but the app never gets the response.
  FutureOr<void> Function(http.Request request, http.Response response)? afterApply;

  int _etags = 0;

  FakeCalendar addCalendar(String slug, String name, {String? color = '#039BE5', bool readOnly = false}) =>
      calendars['$homePath$slug/'] = FakeCalendar(name, color: color, readOnly: readOnly);

  /// Changes a resource the way another device would. Returns its ETag.
  String putObject(String slug, String file, String ics) =>
      _store(calendars['$homePath$slug/']!, '$homePath$slug/$file', ics);

  void removeObject(String slug, String file) {
    final cal = calendars['$homePath$slug/']!;
    _remove(cal, '$homePath$slug/$file');
  }

  /// Raw contents of the resources of a calendar.
  List<String> contents(String slug) =>
      [for (final o in calendars['$homePath$slug/']!.objects.values) o.ics];

  /// An error answer, for [intercept].
  static http.Response refusal(int status) => http.Response('', status);

  CalDavClient client([String? username, String? pass]) => CalDavClient(
      username: username ?? user, password: pass ?? password, client: MockClient(handle));

  String _store(FakeCalendar cal, String path, String ics) {
    final etag = '"e${++_etags}"';
    cal.objects[path] = (etag: etag, ics: ics);
    cal.changes[path] = ++cal.revision;
    return etag;
  }

  void _remove(FakeCalendar cal, String path) {
    cal.objects.remove(path);
    cal.changes[path] = ++cal.revision;
  }

  Future<http.Response> handle(http.Request request) async {
    log.add('${request.method} ${request.url.path}');
    requests.add(request);
    final replaced = await intercept?.call(request);
    if (replaced != null) return replaced;
    final expected = 'Basic ${base64.encode(utf8.encode('$user:$password'))}';
    final response = request.headers['Authorization'] == expected
        ? _apply(request)
        : http.Response('', 401);
    await afterApply?.call(request, response);
    return response;
  }

  http.Response _apply(http.Request r) {
    final path = Uri.decodeFull(r.url.path);
    if (accountApi && path.startsWith('/api/me')) return _account(r, path);
    final collection = path.endsWith('/') ? path : path.substring(0, path.lastIndexOf('/') + 1);
    final cal = calendars[collection];
    switch (r.method) {
      case 'PROPFIND':
        if (path == homePath) {
          return _multistatus([
            '<d:response><d:href>$homePath</d:href>${_ok('<d:resourcetype><d:collection/></d:resourcetype>')}</d:response>',
            if (r.headers['Depth'] != '0')
              for (final e in calendars.entries) _calendarResponse(e.key, e.value),
          ]);
        }
        if (cal != null && path == collection) {
          return _multistatus([
            _calendarResponse(collection, cal),
            if (r.headers['Depth'] == '1')
              for (final o in cal.objects.entries)
                '<d:response><d:href>${o.key}</d:href>${_ok('<d:getetag>${_x(o.value.etag)}</d:getetag>')}</d:response>',
          ]);
        }
        if (path == '/' || path == '/dav/' || path == '/.well-known/caldav') {
          return _multistatus([
            '<d:response><d:href>$path</d:href>${_ok('<d:current-user-principal><d:href>/dav/principals/$user/</d:href></d:current-user-principal>')}</d:response>'
          ]);
        }
        if (path == '/dav/principals/$user/') {
          return _multistatus([
            '<d:response><d:href>$path</d:href>${_ok('<c:calendar-home-set><d:href>$homePath</d:href></c:calendar-home-set>')}</d:response>'
          ]);
        }
        return http.Response('', 404);
      case 'REPORT':
        if (cal == null) return http.Response('', 404);
        final doc = XmlDocument.parse(utf8.decode(r.bodyBytes)).rootElement;
        if (doc.name.local == 'sync-collection') return _syncCollection(collection, cal, doc);
        final withData = doc.findAllElements('calendar-data', namespaceUri: '*').isNotEmpty;
        final hrefs = doc.name.local == 'calendar-multiget'
            ? [
                for (final h in doc.findElements('href', namespaceUri: '*'))
                  Uri.decodeFull(Uri.parse(h.innerText.trim()).path)
              ]
            : cal.objects.keys.toList();
        return _multistatus([
          for (final h in hrefs)
            if (cal.objects[h] case final o?)
              '<d:response><d:href>$h</d:href>${_ok('<d:getetag>${_x(o.etag)}</d:getetag>${withData ? '<c:calendar-data>${_x(o.ics)}</c:calendar-data>' : ''}')}</d:response>'
            else
              '<d:response><d:href>$h</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>',
        ]);
      case 'GET':
        final o = cal?.objects[path];
        if (o == null) return http.Response('', 404);
        return http.Response.bytes(utf8.encode(o.ics), 200,
            headers: {'etag': o.etag, 'content-type': 'text/calendar; charset=utf-8'});
      case 'PUT':
        if (cal == null) return http.Response('', 409);
        if (cal.readOnly) return http.Response('', 403);
        final old = cal.objects[path];
        if (_preconditionFails(r, old?.etag)) return http.Response('', 412);
        final etag = _store(cal, path, utf8.decode(r.bodyBytes));
        return http.Response('', old == null ? 201 : 204, headers: {'etag': etag});
      case 'DELETE':
        if (cal != null && path == collection) {
          calendars.remove(collection);
          return http.Response('', 204);
        }
        final old = cal?.objects[path];
        if (cal == null || old == null) return http.Response('', 404);
        if (_preconditionFails(r, old.etag)) return http.Response('', 412);
        _remove(cal, path);
        return http.Response('', 204);
      case 'MKCALENDAR':
        if (cal != null) return http.Response('', 405);
        final doc = XmlDocument.parse(utf8.decode(r.bodyBytes));
        calendars[path] = FakeCalendar(
          doc.findAllElements('displayname', namespaceUri: '*').first.innerText,
          color: doc.findAllElements('calendar-color', namespaceUri: '*').firstOrNull?.innerText,
        );
        return http.Response('', 201);
      case 'PROPPATCH':
        if (cal == null) return http.Response('', 404);
        final doc = XmlDocument.parse(utf8.decode(r.bodyBytes));
        final name = doc.findAllElements('displayname', namespaceUri: '*').firstOrNull?.innerText;
        final color = doc.findAllElements('calendar-color', namespaceUri: '*').firstOrNull?.innerText;
        final status = cal.readOnly ? '403 Forbidden' : '200 OK';
        if (!cal.readOnly) {
          cal.name = name ?? cal.name;
          cal.color = color ?? cal.color;
          cal.revision++;
        }
        return _multistatus([
          '<d:response><d:href>$path</d:href><d:propstat><d:prop>${name == null ? '' : '<d:displayname/>'}${color == null ? '' : '<i:calendar-color/>'}</d:prop><d:status>HTTP/1.1 $status</d:status></d:propstat></d:response>'
        ]);
    }
    return http.Response('', 405);
  }

  http.Response _syncCollection(String collection, FakeCalendar cal, XmlElement doc) {
    if (!syncCollection) return http.Response('', 403);
    final token = doc.findElements('sync-token', namespaceUri: '*').first.innerText;
    final since = int.parse(token.split('/').last);
    if (since < cal.oldestRevision) return http.Response('', 403);
    final changed = cal.changes.entries.where((e) => e.value > since).toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final page = changed.take(syncPage).toList();
    final complete = page.length == changed.length;
    return _multistatus([
      for (final MapEntry(key: path) in page)
        if (cal.objects[path] case final o?)
          '<d:response><d:href>$path</d:href>${_ok('<d:getetag>${_x(o.etag)}</d:getetag>')}</d:response>'
        else
          '<d:response><d:href>$path</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>',
      if (!complete)
        '<d:response><d:href>$collection</d:href><d:status>HTTP/1.1 507 Insufficient Storage</d:status></d:response>',
      '<d:sync-token>${_token(complete ? cal.revision : page.last.value)}</d:sync-token>',
    ]);
  }

  String _token(int revision) => '$host/ns/sync/$revision';

  http.Response _account(http.Request r, String path) {
    const json = {'content-type': 'application/json; charset=utf-8'};
    if (r.method == 'GET' && path == '/api/me') {
      return http.Response(jsonEncode({'username': user, 'isAdmin': false}), 200, headers: json);
    }
    if (r.method == 'PUT' && path == '/api/me/password') {
      final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
      if (body['currentPassword'] != password) return http.Response('', 403);
      final next = body['newPassword'] as String;
      if (next.length < 8) {
        return http.Response(jsonEncode({'title': 'Bad Request', 'detail': 'At least 8 characters'}), 400,
            headers: json);
      }
      password = next;
      return http.Response('', 204);
    }
    return http.Response('', 404);
  }

  static bool _preconditionFails(http.Request r, String? etag) {
    final match = r.headers['If-Match'], none = r.headers['If-None-Match'];
    if (none == '*' && etag != null) return true;
    if (match == null) return false;
    return match == '*' ? etag == null : match != etag;
  }

  String _calendarResponse(String path, FakeCalendar cal) => '<d:response><d:href>$path</d:href>${_ok('''
<d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>${_x(cal.name)}</d:displayname>
<cs:getctag>c${cal.revision}</cs:getctag>${cal.color == null ? '' : '<i:calendar-color>${cal.color}</i:calendar-color>'}
<c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>
${syncCollection ? '<d:sync-token>${_token(cal.revision)}</d:sync-token><d:supported-report-set><d:supported-report><d:report><d:sync-collection/></d:report></d:supported-report></d:supported-report-set>' : ''}
<d:current-user-privilege-set><d:privilege>${cal.readOnly ? '<d:read/>' : '<d:all/>'}</d:privilege></d:current-user-privilege-set>''')}</d:response>';

  static String _ok(String props) =>
      '<d:propstat><d:prop>$props</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>';

  static http.Response _multistatus(List<String> responses) => http.Response.bytes(
      utf8.encode('<?xml version="1.0" encoding="utf-8"?><d:multistatus xmlns:d="DAV:" '
          'xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" '
          'xmlns:i="http://apple.com/ns/ical/">${responses.join()}</d:multistatus>'),
      207,
      headers: {'content-type': 'application/xml; charset=utf-8'});

  static String _x(String s) => const HtmlEscape(HtmlEscapeMode.element).convert(s);
}
