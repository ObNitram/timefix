import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show HandshakeException, HttpException, InternetAddress, InternetAddressType, SocketException, TlsException;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../../core/colors.dart';

const _dav = 'DAV:';
const _caldav = 'urn:ietf:params:xml:ns:caldav';
const _cs = 'http://calendarserver.org/ns/';
const _apple = 'http://apple.com/ns/ical/';

class CalDavException implements Exception {
  CalDavException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

class CalDavAuthException extends CalDavException {
  CalDavAuthException() : super(text, statusCode: 401);
  static const text = 'Authentication failed (401)';
}

/// The resource was modified on the server since it was last downloaded.
class CalDavConflictException extends CalDavException {
  CalDavConflictException() : super('Modified on the server (412)', statusCode: 412);
}

/// The password would travel unencrypted: `http://` is accepted only for a
/// server of the local network.
class InsecureUrlException extends CalDavException {
  InsecureUrlException(this.host) : super('HTTPS is required for $host');
  final String host;
}

/// The server sends the app to another host. The password is not sent there
/// unless the user enters that address.
class CalDavRedirectException extends CalDavException {
  CalDavRedirectException(this.target) : super('Redirected to ${target.host}');
  final Uri target;
}

/// The current password given to change it is wrong.
class WrongPasswordException extends CalDavException {
  WrongPasswordException() : super('Wrong current password', statusCode: 403);
}

/// The server refused the new password; [reason] is its explanation.
class PasswordRejectedException extends CalDavException {
  PasswordRejectedException(this.reason) : super(reason ?? 'Password refused', statusCode: 400);
  final String? reason;
}

/// True when the server could not be reached or did not answer: the request
/// may be tried again as it is.
bool isNetworkError(Object e) =>
    e is SocketException ||
    e is http.ClientException ||
    e is TimeoutException ||
    e is TlsException ||
    e is HttpException;

/// True when a request that failed with [e] surely never reached the server.
/// After any other network error it may have been carried out.
bool wasNeverSent(Object e) =>
    e is HandshakeException ||
    e is SocketException &&
        (e.message.startsWith('Failed host lookup') ||
            // Refused, network or host unreachable (Linux, Darwin).
            const {111, 61, 101, 51, 113, 65}.contains(e.osError?.errorCode));

/// True when the server failed or is too busy: trying again later can work.
bool isTemporaryError(Object e) =>
    e is CalDavException && switch (e.statusCode) { null => false, 408 || 425 || 429 => true, final c => c >= 500 };

/// Whether [host] is on the local network (or a private one like a VPN),
/// where servers often have no certificate.
bool isLocalHost(String host) {
  final h = host.toLowerCase();
  final address = InternetAddress.tryParse(h);
  if (address == null) {
    return !h.contains('.') ||
        const ['.local', '.localhost', '.lan', '.home', '.internal', '.home.arpa', '.localdomain', '.ts.net']
            .any(h.endsWith);
  }
  if (address.isLoopback || address.isLinkLocal) return true;
  final b = address.rawAddress;
  if (address.type == InternetAddressType.IPv6) return b[0] & 0xFE == 0xFC;
  return b[0] == 10 ||
      b[0] == 172 && b[1] & 0xF0 == 16 ||
      b[0] == 192 && b[1] == 168 ||
      b[0] == 100 && b[1] & 0xC0 == 64;
}

class CalDavCalendar {
  CalDavCalendar({
    required this.url,
    required this.displayName,
    this.color,
    this.ctag,
    this.syncToken,
    this.readOnly = false,
  });

  final Uri url;
  final String displayName;
  final Color? color;
  final String? ctag;

  /// State of the collection for [CalDavClient.changesSince]; null when the
  /// server does not support it.
  final String? syncToken;
  final bool readOnly;
}

class CalDavObject {
  CalDavObject({required this.url, required this.etag, required this.data});
  final Uri url;
  final String? etag;
  final String data;
}

class CalDavAccount {
  CalDavAccount({required this.principal, required this.home, required this.calendars});
  final Uri principal;
  final Uri home;
  final List<CalDavCalendar> calendars;
}

/// What changed in a calendar since a sync token (RFC 6578).
class CalDavChanges {
  CalDavChanges({required this.etags, required this.removed, required this.syncToken});

  /// ETag of the resources added or changed.
  final Map<Uri, String?> etags;
  final Set<Uri> removed;
  final String syncToken;
}

/// Minimal CalDAV client (RFC 4791): discovery, calendar listing, event
/// download and writes with ETag preconditions. Call [close] when done.
class CalDavClient {
  CalDavClient({
    required this.username,
    required this.password,
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
    this.allowInsecure = kDebugMode,
  }) : _client = client ?? http.Client();

  final String username;
  final String password;
  final http.Client _client;

  /// Longest wait for the response, then between two parts of its body: a
  /// large calendar on a slow link may take longer in total.
  final Duration timeout;

  /// Accepts `http://` for any host.
  final bool allowInsecure;

  String get _auth => 'Basic ${base64.encode(utf8.encode('$username:$password'))}';

  /// Accepts "cal.example.com", "https://cal.example.com" or a full DAV URL.
  static Uri normalizeServerUrl(String input) {
    var url = input.trim();
    if (!url.contains('://')) url = 'https://$url';
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw CalDavException('Invalid URL');
    }
    return uri.path.isEmpty ? uri.replace(path: '/') : uri;
  }

  // ---------------------------------------------------------------------------
  // HTTP
  // ---------------------------------------------------------------------------

  Future<_Response> _send(
    String method,
    Uri url, {
    String? body,
    String contentType = 'application/xml; charset=utf-8',
    Map<String, String> headers = const {},
  }) async {
    var target = url;
    for (var redirects = 0; redirects < 5; redirects++) {
      _checkTransport(target);
      final request = http.Request(method, target)
        ..followRedirects = false
        ..headers['Authorization'] = _auth
        ..headers.addAll(headers);
      if (body != null) {
        request.headers['Content-Type'] = contentType;
        request.bodyBytes = utf8.encode(body);
      }
      final streamed = await _client.send(request).timeout(timeout);
      final response = await http.Response.fromStream(http.StreamedResponse(
        streamed.stream.timeout(timeout),
        streamed.statusCode,
        headers: streamed.headers,
        reasonPhrase: streamed.reasonPhrase,
      ));
      final location = response.headers['location'];
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode) && location != null) {
        target = _redirect(target, location);
        continue;
      }
      if (response.statusCode == 401) throw CalDavAuthException();
      return _Response(target, response);
    }
    throw CalDavException('Too many redirects');
  }

  void _checkTransport(Uri url) {
    if (url.isScheme('http') && !allowInsecure && !isLocalHost(url.host)) {
      throw InsecureUrlException(url.host);
    }
  }

  /// Target of a redirect, which will receive the password: never another
  /// host. A server behind an HTTPS proxy may believe it is reached over
  /// `http://`: stay on HTTPS.
  static Uri _redirect(Uri from, String location) {
    final to = from.resolve(location);
    if (to.host != from.host) throw CalDavRedirectException(to);
    if (to.scheme == from.scheme) {
      if (to.port != from.port) throw CalDavRedirectException(to);
      return to;
    }
    if (to.isScheme('https')) return to;
    final secured = to.replace(scheme: from.scheme, port: from.port);
    if (secured == from) throw InsecureUrlException(to.host);
    return secured;
  }

  Future<List<_DavResponse>> _propfind(Uri url, String props, {int depth = 0}) async {
    final r = await _send('PROPFIND', url, headers: {'Depth': '$depth'}, body: '''
<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:i="http://apple.com/ns/ical/">
  <d:prop>$props</d:prop>
</d:propfind>''');
    return _parseMultistatus(r, 'PROPFIND').responses;
  }

  // ---------------------------------------------------------------------------
  // Discovery
  // ---------------------------------------------------------------------------

  /// Finds the principal and calendar home from a server URL, then lists the
  /// calendars.
  Future<CalDavAccount> discover(String serverUrl) async {
    final base = normalizeServerUrl(serverUrl);
    _checkTransport(base);
    final candidates = <Uri>[
      base,
      base.replace(path: '/.well-known/caldav'),
      base.replace(path: '/dav/'),
    ];
    Uri? principal;
    CalDavException? lastError;
    CalDavException? refusedRedirect;
    for (final candidate in candidates) {
      try {
        final responses = await _propfind(candidate, '<d:current-user-principal/>');
        final found = responses.map((r) => r.href(_dav, 'current-user-principal')).nonNulls.firstOrNull;
        if (found != null) {
          if (found.host != base.host) throw CalDavRedirectException(found);
          principal = found;
          break;
        }
      } on CalDavAuthException {
        rethrow;
      } on CalDavException catch (e) {
        lastError = e;
        if (e is CalDavRedirectException || e is InsecureUrlException) refusedRedirect = e;
      }
    }
    if (principal == null) {
      throw refusedRedirect ?? lastError ?? CalDavException('No CalDAV service found at $base');
    }

    final p = await _propfind(principal, '<c:calendar-home-set/>');
    final home = p.map((r) => r.href(_caldav, 'calendar-home-set')).nonNulls.firstOrNull;
    if (home == null) throw CalDavException('No calendar home for this account');
    // The home may be on another host (iCloud): the server already has the
    // password and vouches for it, but it must not go there unencrypted.
    if (principal.isScheme('https') && !home.isScheme('https')) throw InsecureUrlException(home.host);
    return CalDavAccount(principal: principal, home: home, calendars: await listCalendars(home));
  }

  /// Calendars of the account.
  Future<List<CalDavCalendar>> listCalendars(Uri home) => _calendars(home, depth: 1);

  /// Current state of one calendar; null when [url] is not a calendar.
  Future<CalDavCalendar?> calendar(Uri url) async => (await _calendars(url, depth: 0)).firstOrNull;

  Future<List<CalDavCalendar>> _calendars(Uri from, {required int depth}) async {
    final responses = await _propfind(from, '''
<d:resourcetype/><d:displayname/><cs:getctag/><d:sync-token/><d:supported-report-set/><i:calendar-color/>
<d:current-user-privilege-set/><c:supported-calendar-component-set/>''', depth: depth);
    final result = <CalDavCalendar>[];
    for (final r in responses) {
      final type = r.prop(_dav, 'resourcetype');
      if (type == null || type.getElement('calendar', namespaceUri: _caldav) == null) continue;
      final comps = r.prop(_caldav, 'supported-calendar-component-set');
      if (comps != null) {
        final names = comps
            .findElements('comp', namespaceUri: _caldav)
            .map((c) => c.getAttribute('name')?.toUpperCase());
        if (!names.contains('VEVENT')) continue;
      }
      final privileges = r.prop(_dav, 'current-user-privilege-set');
      final writable = privileges == null ||
          privileges.findAllElements('*', namespaceUri: _dav).any(
              (e) => const {'write', 'write-content', 'all', 'bind'}.contains(e.name.local));
      final url = r.url;
      // The password only goes to the host of the account.
      if (url.host != from.host) continue;
      final name = r.prop(_dav, 'displayname')?.innerText.trim();
      final reports = r.prop(_dav, 'supported-report-set');
      final canSync =
          reports == null || reports.findAllElements('sync-collection', namespaceUri: _dav).isNotEmpty;
      result.add(CalDavCalendar(
        url: url,
        displayName: (name == null || name.isEmpty)
            ? Uri.decodeComponent(url.pathSegments.where((s) => s.isNotEmpty).last)
            : name,
        color: _parseColor(r.prop(_apple, 'calendar-color')?.innerText),
        ctag: _text(r.prop(_cs, 'getctag')),
        syncToken: canSync ? _text(r.prop(_dav, 'sync-token')) : null,
        readOnly: !writable,
      ));
    }
    return result;
  }

  static Color? _parseColor(String? value) {
    if (value == null) return null;
    final v = value.trim();
    if (!v.startsWith('#') || v.length < 7) return null;
    return parseHexColor(v.substring(0, 7));
  }

  // ---------------------------------------------------------------------------
  // Objects
  // ---------------------------------------------------------------------------

  /// Downloads every VEVENT resource of a calendar.
  Future<List<CalDavObject>> fetchEvents(Uri calendar) async =>
      _objects(await _query(calendar, '<d:getetag/><c:calendar-data/>'));

  /// ETag of every VEVENT resource of a calendar.
  Future<Map<Uri, String?>> listEtags(Uri calendar) async => {
        for (final r in await _query(calendar, '<d:getetag/>'))
          if (r.status == null && r.url.host == calendar.host) r.url: _text(r.prop(_dav, 'getetag')),
      };

  Future<List<_DavResponse>> _query(Uri calendar, String props) async {
    final r = await _send('REPORT', calendar, headers: {'Depth': '1'}, body: '''
<?xml version="1.0" encoding="utf-8"?>
<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:prop>$props</d:prop>
  <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT"/></c:comp-filter></c:filter>
</c:calendar-query>''');
    return _parseMultistatus(r, 'REPORT').responses;
  }

  /// Downloads some resources of a calendar. Those that no longer exist are
  /// left out.
  Future<List<CalDavObject>> multiget(Uri calendar, Iterable<Uri> urls) async {
    final r = await _send('REPORT', calendar, headers: {'Depth': '1'}, body: '''
<?xml version="1.0" encoding="utf-8"?>
<c:calendar-multiget xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:prop><d:getetag/><c:calendar-data/></d:prop>
  ${[for (final u in urls) '<d:href>${_xmlEscape(u.path)}</d:href>'].join()}
</c:calendar-multiget>''');
    return _objects(_parseMultistatus(r, 'REPORT').responses);
  }

  static List<CalDavObject> _objects(List<_DavResponse> responses) => [
        for (final r in responses)
          if (r.prop(_caldav, 'calendar-data') case final data?)
            CalDavObject(url: r.url, etag: _text(r.prop(_dav, 'getetag')), data: data.innerText),
      ];

  /// What changed since [token] (sync-collection, RFC 6578), or null when the
  /// server cannot tell (token too old, report refused): compare all the
  /// ETags then.
  Future<CalDavChanges?> changesSince(Uri calendar, String token) async {
    final etags = <Uri, String?>{};
    final removed = <Uri>{};
    // The server may send a long list in several parts (status 507).
    for (var part = 0; part < 100; part++) {
      final r = await _send('REPORT', calendar, headers: {'Depth': '0'}, body: '''
<?xml version="1.0" encoding="utf-8"?>
<d:sync-collection xmlns:d="DAV:">
  <d:sync-token>${_xmlEscape(token)}</d:sync-token>
  <d:sync-level>1</d:sync-level>
  <d:prop><d:getetag/></d:prop>
</d:sync-collection>''');
      if (r.response.statusCode >= 400 && r.response.statusCode < 500 && r.response.statusCode != 429) {
        return null;
      }
      final result = _parseMultistatus(r, 'REPORT');
      final next = result.syncToken;
      if (next == null) return null;
      var truncated = false;
      for (final item in result.responses) {
        if (item.status == 507) {
          truncated = true;
        } else if (item.url.path.endsWith('/') || item.url.host != calendar.host) {
          continue;
        } else if (item.status == 404 || item.status == 410) {
          removed.add(item.url);
          etags.remove(item.url);
        } else {
          etags[item.url] = _text(item.prop(_dav, 'getetag'));
          removed.remove(item.url);
        }
      }
      if (!truncated) return CalDavChanges(etags: etags, removed: removed, syncToken: next);
      if (next == token) return null;
      token = next;
    }
    return null;
  }

  /// Downloads one resource; null when it does not exist.
  Future<CalDavObject?> get(Uri url) async {
    // A proxy that compresses the answer changes the ETag, which would then
    // never match again.
    final r = await _send('GET', url, headers: {'Accept-Encoding': 'identity'});
    final code = r.response.statusCode;
    if (code == 404 || code == 410) return null;
    if (code != 200) throw CalDavException('GET $code', statusCode: code);
    return CalDavObject(
      url: url,
      etag: r.response.headers['etag'],
      data: utf8.decode(r.response.bodyBytes, allowMalformed: true),
    );
  }

  /// Creates ([create]) or replaces a resource; returns the new ETag if the
  /// server sent one.
  Future<String?> put(Uri url, String ics, {String? ifMatch, bool create = false}) async {
    final r = await _send('PUT', url, body: ics, contentType: 'text/calendar; charset=utf-8', headers: {
      if (create) 'If-None-Match': '*',
      if (!create && ifMatch != null) 'If-Match': ifMatch,
    });
    final code = r.response.statusCode;
    if (code == 412) throw CalDavConflictException();
    if (code != 200 && code != 201 && code != 204) {
      throw CalDavException('PUT $code: ${_errorText(r.response)}', statusCode: code);
    }
    return r.response.headers['etag'];
  }

  /// Deletes a resource; false when there was none any more.
  Future<bool> delete(Uri url, {String? ifMatch}) async {
    final r = await _send('DELETE', url, headers: {'If-Match': ?ifMatch});
    final code = r.response.statusCode;
    if (code == 412) throw CalDavConflictException();
    if (code == 404 || code == 410) return false;
    if (code != 200 && code != 204) throw CalDavException('DELETE $code', statusCode: code);
    return true;
  }

  // ---------------------------------------------------------------------------
  // Calendars
  // ---------------------------------------------------------------------------

  /// Creates a calendar collection under [home].
  Future<Uri> makeCalendar(Uri home, String slug, String displayName, Color color) async {
    final url = home.resolve('${Uri.encodeComponent(slug)}/');
    final r = await _send('MKCALENDAR', url, body: '''
<?xml version="1.0" encoding="utf-8"?>
<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:i="http://apple.com/ns/ical/">
  <d:set><d:prop>
    <d:displayname>${_xmlEscape(displayName)}</d:displayname>
    <i:calendar-color>${_hex(color)}</i:calendar-color>
    <c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>
  </d:prop></d:set>
</c:mkcalendar>''');
    if (r.response.statusCode != 201) {
      throw CalDavException('MKCALENDAR ${r.response.statusCode}', statusCode: r.response.statusCode);
    }
    return url;
  }

  /// Renames a calendar.
  Future<void> renameCalendar(Uri url, String name) =>
      _setProperty(url, 'displayname', _dav, '<d:displayname>${_xmlEscape(name)}</d:displayname>');

  Future<void> recolorCalendar(Uri url, Color color) => _setProperty(
      url, 'calendar-color', _apple, '<i:calendar-color>${_hex(color)}</i:calendar-color>');

  /// The answer to PROPPATCH is 207 even when the change is refused: the
  /// status of the property tells.
  Future<void> _setProperty(Uri url, String name, String ns, String element) async {
    final r = await _send('PROPPATCH', url, body: '''
<?xml version="1.0" encoding="utf-8"?>
<d:propertyupdate xmlns:d="DAV:" xmlns:i="http://apple.com/ns/ical/">
  <d:set><d:prop>$element</d:prop></d:set>
</d:propertyupdate>''');
    final result = _parseMultistatus(r, 'PROPPATCH').responses.firstOrNull;
    final status = result?.statusOf(ns, name) ?? result?.status ?? 200;
    if (status != 200) throw CalDavException('PROPPATCH $status', statusCode: status);
  }

  /// Deletes a calendar with all its events.
  Future<void> deleteCalendar(Uri url) => delete(url);

  static String _hex(Color color) =>
      '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  // ---------------------------------------------------------------------------
  // Account (TimeFix server)
  // ---------------------------------------------------------------------------

  /// Address of the account on a TimeFix server, from the calendar home
  /// (`<root>/dav/calendars/<user>/`); null for another path.
  static Uri? _accountUrl(Uri home, String path) {
    final i = home.path.lastIndexOf('/dav/calendars/');
    return i < 0 ? null : home.replace(path: '${home.path.substring(0, i)}/api/me$path');
  }

  /// Whether [home] is on a TimeFix server, where the user can change the
  /// password (CalDAV has no such request).
  Future<bool> canChangePassword(Uri home) async {
    final url = _accountUrl(home, '');
    if (url == null) return false;
    final r = await _send('GET', url, headers: {'Accept': 'application/json'});
    return r.response.statusCode == 200 && _json(r.response)?['username'] is String;
  }

  /// Throws [WrongPasswordException] or [PasswordRejectedException].
  Future<void> changePassword(Uri home, {required String current, required String next}) async {
    final url = _accountUrl(home, '/password');
    if (url == null) throw UnsupportedError('Password change');
    final r = await _send('PUT', url,
        contentType: 'application/json; charset=utf-8',
        body: jsonEncode({'currentPassword': current, 'newPassword': next}));
    switch (r.response.statusCode) {
      case 200 || 204:
        return;
      case 400:
        final problem = _json(r.response);
        throw PasswordRejectedException((problem?['detail'] ?? problem?['title']) as String?);
      case 403:
        throw WrongPasswordException();
      case final code:
        throw CalDavException('PUT $code', statusCode: code);
    }
  }

  static Map<String, Object?>? _json(http.Response r) {
    try {
      return (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, Object?>();
    } catch (_) {
      return null;
    }
  }

  static String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String _errorText(http.Response r) {
    final body = r.body;
    return body.length > 200 ? body.substring(0, 200) : body;
  }

  void close() => _client.close();

  // ---------------------------------------------------------------------------
  // Multistatus parsing
  // ---------------------------------------------------------------------------

  static String? _text(XmlElement? e) {
    final v = e?.innerText.trim();
    return v == null || v.isEmpty ? null : v;
  }

  static final _statusCode = RegExp(r'\s(\d{3})(?:\s|$)');

  static int? _status(XmlElement parent) {
    final line = parent.getElement('status', namespaceUri: _dav)?.innerText.trim();
    return line == null ? null : int.tryParse(_statusCode.firstMatch(line)?.group(1) ?? '');
  }

  static ({List<_DavResponse> responses, String? syncToken}) _parseMultistatus(_Response r, String method) {
    final code = r.response.statusCode;
    if (code != 207) throw CalDavException('$method $code on ${r.url}', statusCode: code);
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(utf8.decode(r.response.bodyBytes, allowMalformed: true));
    } on XmlException catch (e) {
      throw CalDavException('Invalid XML response: ${e.message}');
    }
    return (
      responses: [
        for (final item in doc.findAllElements('response', namespaceUri: _dav))
          if (_resolve(r.url, _text(item.getElement('href', namespaceUri: _dav))) case final url?)
            _DavResponse(
              r.url,
              url,
              _status(item),
              [
                for (final ps in item.findElements('propstat', namespaceUri: _dav))
                  for (final p in ps.getElement('prop', namespaceUri: _dav)?.childElements ?? const <XmlElement>[])
                    (_status(ps) ?? 200, p),
              ],
            ),
      ],
      syncToken: _text(doc.rootElement.getElement('sync-token', namespaceUri: _dav)),
    );
  }
}

/// The address [href] of a multistatus received from [base]. A server behind
/// an HTTPS proxy may write `http://` addresses: keep the scheme and port it
/// was reached by.
Uri? _resolve(Uri base, String? href) {
  final uri = href == null ? null : Uri.tryParse(href);
  if (uri == null) return null;
  final u = base.resolveUri(uri);
  return u.host == base.host && u.scheme != base.scheme
      ? u.replace(scheme: base.scheme, port: base.port)
      : u;
}

class _Response {
  _Response(this.url, this.response);
  final Uri url;
  final http.Response response;
}

class _DavResponse {
  _DavResponse(this._base, this.url, this.status, this._props);

  final Uri _base;
  final Uri url;

  /// Status of the resource itself (e.g. 404), without properties then.
  final int? status;
  final List<(int, XmlElement)> _props;

  static bool _is(XmlElement p, String ns, String name) => p.name.local == name && p.namespaceUri == ns;

  XmlElement? prop(String ns, String name) =>
      _props.where((p) => p.$1 == 200 && _is(p.$2, ns, name)).firstOrNull?.$2;

  int? statusOf(String ns, String name) => _props.where((p) => _is(p.$2, ns, name)).firstOrNull?.$1;

  /// The DAV:href inside a property.
  Uri? href(String ns, String name) =>
      _resolve(_base, CalDavClient._text(prop(ns, name)?.getElement('href', namespaceUri: _dav)));
}
