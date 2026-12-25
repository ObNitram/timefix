import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:timefix/data/caldav/caldav_client.dart';

http.Response _xml(String body, {int status = 207}) =>
    http.Response.bytes(body.codeUnits, status, headers: {'content-type': 'application/xml'});

void main() {
  test('discovery follows the well-known redirect and lists VEVENT calendars', () async {
    final requests = <String>[];
    final client = MockClient((r) async {
      requests.add('${r.method} ${r.url.path}');
      expect(r.headers['Authorization'], startsWith('Basic '));
      switch ((r.method, r.url.path)) {
        case ('PROPFIND', '/'):
          return http.Response('', 404);
        case ('PROPFIND', '/.well-known/caldav'):
          return http.Response('', 301, headers: {'location': '/remote.php/dav/'});
        case ('PROPFIND', '/remote.php/dav/'):
          return _xml('''<d:multistatus xmlns:d="DAV:"><d:response><d:href>/remote.php/dav/</d:href>
            <d:propstat><d:prop><d:current-user-principal><d:href>/remote.php/dav/principals/users/bob/</d:href>
            </d:current-user-principal></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>''');
        case ('PROPFIND', '/remote.php/dav/principals/users/bob/'):
          return _xml('''<multistatus xmlns="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav"><response>
            <href>/remote.php/dav/principals/users/bob/</href><propstat><prop><C:calendar-home-set>
            <href>https://cloud.example.com/remote.php/dav/calendars/bob/</href></C:calendar-home-set></prop>
            <status>HTTP/1.1 200 OK</status></propstat></response></multistatus>''');
        case ('PROPFIND', '/remote.php/dav/calendars/bob/'):
          expect(r.headers['Depth'], '1');
          return _xml('''<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"
              xmlns:cs="http://calendarserver.org/ns/" xmlns:x="http://apple.com/ns/ical/">
            <d:response><d:href>/remote.php/dav/calendars/bob/</d:href><d:propstat><d:prop>
              <d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
            <d:response><d:href>/remote.php/dav/calendars/bob/personal/</d:href><d:propstat><d:prop>
              <d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>Perso</d:displayname>
              <cs:getctag>42</cs:getctag><x:calendar-color>#33B679FF</x:calendar-color>
              <c:supported-calendar-component-set><c:comp name="VEVENT"/><c:comp name="VTODO"/></c:supported-calendar-component-set>
              <d:current-user-privilege-set><d:privilege><d:all/></d:privilege></d:current-user-privilege-set>
              </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
              <d:propstat><d:prop><d:sync-token/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat></d:response>
            <d:response><d:href>/remote.php/dav/calendars/bob/tasks/</d:href><d:propstat><d:prop>
              <d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>Tâches</d:displayname>
              <c:supported-calendar-component-set><c:comp name="VTODO"/></c:supported-calendar-component-set>
              </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
            <d:response><d:href>/remote.php/dav/calendars/bob/shared/</d:href><d:propstat><d:prop>
              <d:resourcetype><d:collection/><c:calendar/></d:resourcetype>
              <d:current-user-privilege-set><d:privilege><d:read/></d:privilege></d:current-user-privilege-set>
              </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          </d:multistatus>''');
      }
      return http.Response('unexpected ${r.method} ${r.url}', 500);
    });

    final caldav = CalDavClient(username: 'bob', password: 'pw', client: client);
    final account = await caldav.discover('cloud.example.com');
    expect(account.home.toString(), 'https://cloud.example.com/remote.php/dav/calendars/bob/');
    expect(account.calendars.map((c) => c.displayName), ['Perso', 'shared']);
    final perso = account.calendars.first;
    expect(perso.url.toString(), 'https://cloud.example.com/remote.php/dav/calendars/bob/personal/');
    expect(perso.ctag, '42');
    expect(perso.readOnly, isFalse);
    expect(perso.color!.toARGB32(), 0xFF33B679);
    expect(account.calendars.last.readOnly, isTrue);
    expect(requests.first, 'PROPFIND /');
  });

  test('status codes map to typed errors', () async {
    final client = MockClient((r) async => switch (r.method) {
          'PUT' => http.Response('', 412),
          'DELETE' => http.Response('', 404),
          _ => http.Response('', 401),
        });
    final caldav = CalDavClient(username: 'u', password: 'p', client: client);
    final url = Uri.parse('https://x.example/cal/a.ics');
    await expectLater(caldav.put(url, 'x', ifMatch: '"1"'), throwsA(isA<CalDavConflictException>()));
    await caldav.delete(url); // 404: already gone, no error
    await expectLater(caldav.discover('https://x.example'), throwsA(isA<CalDavAuthException>()));
  });

  test('normalizes server URLs', () {
    expect(CalDavClient.normalizeServerUrl('cal.example.com').toString(), 'https://cal.example.com/');
    expect(CalDavClient.normalizeServerUrl('http://10.0.2.2:8080').toString(), 'http://10.0.2.2:8080/');
    expect(() => CalDavClient.normalizeServerUrl('ftp://x'), throwsA(isA<CalDavException>()));
  });

  group('redirects', () {
    /// Hosts that received the password.
    late List<String> hosts;
    setUp(() => hosts = []);

    CalDavClient redirecting(String? Function(Uri url) location) => CalDavClient(
        username: 'alice',
        password: 's3cret',
        allowInsecure: false,
        client: MockClient((r) async {
          if (r.headers.containsKey('Authorization')) hosts.add('${r.url.scheme}://${r.url.host}');
          final to = location(r.url);
          return to == null ? http.Response('', 204) : http.Response('', 302, headers: {'location': to});
        }));

    test('the password is not sent to another host', () async {
      final client = redirecting((u) => u.host == 'cal.example.com' ? 'https://evil.example.com/dav/' : null);
      await expectLater(
          client.discover('cal.example.com'),
          throwsA(isA<CalDavRedirectException>()
              .having((e) => e.target.toString(), 'target', 'https://evil.example.com/dav/')));
      await expectLater(client.put(Uri.parse('https://cal.example.com/a.ics'), 'x'),
          throwsA(isA<CalDavRedirectException>()));
      expect(hosts.toSet(), {'https://cal.example.com'});
    });

    test('nor to another port of the same host', () async {
      final client = redirecting((u) => u.port == 443 ? 'https://cal.example.com:8443/' : null);
      await expectLater(client.delete(Uri.parse('https://cal.example.com/a.ics')),
          throwsA(isA<CalDavRedirectException>()));
    });

    test('never from https to http, even for a proxy that believes it uses http', () async {
      final client = redirecting((u) => u.path == '/a' ? 'http://cal.example.com/a/' : null);
      await client.delete(Uri.parse('https://cal.example.com/a'));
      expect(hosts, ['https://cal.example.com', 'https://cal.example.com']);

      final loop = redirecting((u) => 'http://cal.example.com${u.path}');
      await expectLater(
          loop.delete(Uri.parse('https://cal.example.com/a')), throwsA(isA<InsecureUrlException>()));
      expect(hosts.toSet(), {'https://cal.example.com'});
    });

    test('from http to https on the same host is followed', () async {
      final client = redirecting((u) => u.isScheme('http') ? 'https://nas.local${u.path}' : null);
      await client.delete(Uri.parse('http://nas.local/a.ics'));
      expect(hosts, ['http://nas.local', 'https://nas.local']);
    });
  });

  test('plain http is accepted for the local network only', () async {
    for (final host in [
      'localhost', 'nas', 'nas.local', 'cal.lan', 'box.home.arpa', 'pi.tail1234.ts.net', //
      '127.0.0.1', '10.0.2.2', '172.16.0.1', '172.31.255.1', '192.168.1.10', '169.254.1.1', //
      '100.64.0.1', '100.127.1.1', '::1', 'fd00::1', 'fe80::1',
    ]) {
      expect(isLocalHost(host), isTrue, reason: host);
    }
    for (final host in [
      'cal.example.com', 'local.example.com', '8.8.8.8', '172.32.0.1', '192.169.0.1', '100.128.0.1', //
      '11.0.0.1', '2001:db8::1', 'nas.lan.example.com',
    ]) {
      expect(isLocalHost(host), isFalse, reason: host);
    }

    var requests = 0;
    CalDavClient client({required bool allowInsecure}) => CalDavClient(
        username: 'u',
        password: 'p',
        allowInsecure: allowInsecure,
        client: MockClient((r) async {
          requests++;
          return http.Response('', 404);
        }));
    await expectLater(client(allowInsecure: false).discover('http://cal.example.com'),
        throwsA(isA<InsecureUrlException>().having((e) => e.host, 'host', 'cal.example.com')));
    expect(requests, 0);
    for (final (url, insecure) in [
      ('http://192.168.1.10:8080', false),
      ('https://cal.example.com', false),
      ('http://cal.example.com', true),
    ]) {
      requests = 0;
      await expectLater(client(allowInsecure: insecure).discover(url),
          throwsA(isA<CalDavException>().having((e) => e.statusCode, 'status', 404)));
      expect(requests, 3, reason: url);
    }
  });

  test('a server that never answers does not block for ever', () async {
    final never = Completer<http.Response>();
    final client = CalDavClient(
        username: 'u',
        password: 'p',
        timeout: const Duration(milliseconds: 50),
        client: MockClient((r) => never.future));
    await expectLater(client.put(Uri.parse('https://x.example/a.ics'), 'x'), throwsA(isA<TimeoutException>()));
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('an answer that stops in the middle does not block for ever', () async {
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final client = CalDavClient(
        username: 'u',
        password: 'p',
        timeout: const Duration(milliseconds: 50),
        client: MockClient.streaming((r, _) async {
          body.add(utf8.encode('<d:multistatus xmlns:d="DAV:">'));
          return http.StreamedResponse(body.stream, 207);
        }));
    await expectLater(
        client.fetchEvents(Uri.parse('https://x.example/cal/')), throwsA(isA<TimeoutException>()));
  });

  test('a slow answer that keeps coming is not cut', () async {
    final client = CalDavClient(
        username: 'u',
        password: 'p',
        timeout: const Duration(milliseconds: 400),
        client: MockClient.streaming((r, _) async => http.StreamedResponse(
            Stream.periodic(const Duration(milliseconds: 60), (i) => utf8.encode(' ')).take(10), 200)));
    expect((await client.get(Uri.parse('https://x.example/a.ics')))!.data, ' ' * 10);
  });

  test('PROPPATCH: the status of the property counts, not the one of the answer', () async {
    String answer(String property, String status) =>
        '<d:multistatus xmlns:d="DAV:" xmlns:i="http://apple.com/ns/ical/"><d:response><d:href>/cal/</d:href>'
        '<d:propstat><d:prop>$property</d:prop><d:status>HTTP/1.1 $status</d:status></d:propstat>'
        '</d:response></d:multistatus>';
    final bodies = <String>[];
    final client = CalDavClient(
        username: 'u',
        password: 'p',
        client: MockClient((r) async {
          bodies.add(r.body);
          return _xml(r.body.contains('displayname')
              ? answer('<d:displayname/>', '200 OK')
              : answer('<i:calendar-color/>', '403 Forbidden'));
        }));
    final url = Uri.parse('https://x.example/cal/');
    await client.renameCalendar(url, 'Fêtes & jours fériés <3');
    expect(bodies.single, contains('Fêtes &amp; jours fériés &lt;3'));
    await expectLater(client.recolorCalendar(url, const Color(0xFFD50000)),
        throwsA(isA<CalDavException>().having((e) => e.statusCode, 'status', 403)));
    expect(bodies.last, contains('#D50000'));
  });

  test('which errors mean that a request never left', () {
    const refused = SocketException('Connection refused', osError: OSError('Connection refused', 111));
    const unknownHost = SocketException("Failed host lookup: 'x'");
    const reset = SocketException('Connection reset by peer', osError: OSError('Connection reset by peer', 104));
    for (final (error, network, neverSent) in <(Object, bool, bool)>[
      (refused, true, true),
      (unknownHost, true, true),
      (const HandshakeException('bad certificate'), true, true),
      (reset, true, false),
      (TimeoutException('late'), true, false),
      (http.ClientException('closed'), true, false),
      (CalDavAuthException(), false, false),
    ]) {
      expect((isNetworkError(error), wasNeverSent(error)), (network, neverSent), reason: '$error');
    }
  });
}
