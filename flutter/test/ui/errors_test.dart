import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/calendar/v3.dart' show DetailedApiRequestError;
import 'package:http/http.dart' as http;
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/google/google_calendar_service.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/recurrence_scope.dart';
import 'package:timefix/l10n/generated/app_localizations.dart';
import 'package:timefix/ui/errors.dart';

void main() {
  test('every failure has a kind, from its type or from its text once stored', () {
    CalDavException status(String method, int code) =>
        CalDavException('$method $code on https://cal.test/dav/2026/', statusCode: code);
    for (final (error, kind) in <(Object, ErrorKind)>[
      (const SocketException('Failed host lookup'), ErrorKind.offline),
      (http.ClientException('Connection closed before full header was received'), ErrorKind.offline),
      (CalDavException('ClientException with SocketException: Connection refused'), ErrorKind.offline),
      (IcalFetchException('Network error: SocketException: Failed host lookup'), ErrorKind.offline),
      (TimeoutException('Future not completed'), ErrorKind.timeout),
      (IcalFetchException('Network error: TimeoutException after 0:00:30'), ErrorKind.timeout),
      (const HandshakeException('CERTIFICATE_VERIFY_FAILED'), ErrorKind.certificate),
      (CalDavException('HandshakeException: CERTIFICATE_VERIFY_FAILED: self signed'), ErrorKind.certificate),
      (StateError('Insecure HTTP is not allowed by platform: http://cal.test'), ErrorKind.insecure),
      (CalDavAuthException(), ErrorKind.auth),
      (CalDavConflictException(), ErrorKind.conflict),
      (status('PUT', 403), ErrorKind.forbidden),
      (status('PROPFIND', 404), ErrorKind.notFound),
      (IcalFetchException('HTTP 404'), ErrorKind.notFound),
      (status('PUT', 413), ErrorKind.tooLarge),
      (status('REPORT', 429), ErrorKind.tooManyRequests),
      (status('PUT', 507), ErrorKind.storageFull),
      (status('PROPFIND', 502), ErrorKind.server),
      (status('PROPFIND', 405), ErrorKind.rejected),
      (CalDavException('No CalDAV service found at https://cal.test/'), ErrorKind.notACalendar),
      (CalDavException('Invalid URL'), ErrorKind.invalidUrl),
      (ReadOnlyCalendarException(), ErrorKind.readOnly),
      (GoogleAuthRequiredException(), ErrorKind.googleSignIn),
      (StateError('nothing known'), ErrorKind.unknown),
    ]) {
      expect(classifyError(error), kind, reason: '$error');
      expect(classifyErrorText('$error'), kind, reason: 'text of $error');
    }
    expect(classifyError(DetailedApiRequestError(403, 'Forbidden')), ErrorKind.forbidden);
    expect(classifyError(const GoogleSignInException(code: GoogleSignInExceptionCode.canceled)),
        ErrorKind.cancelled);
  });

  testWidgets('messages never show the technical text', (tester) async {
    late BuildContext context;
    for (final locale in AppLocalizations.supportedLocales) {
      await tester.pumpWidget(MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }),
      ));
      await tester.pumpAndSettle();
      for (final error in [
        StateError('zzz'),
        const SocketException('zzz'),
        CalDavException('PUT 500: zzz', statusCode: 500),
        CalDavException('zzz'),
        IcalFetchException('zzz'),
      ]) {
        expect(describeError(context, error), isNot(contains('zzz')));
        expect(describeSyncError(context, '$error'), isNot(contains('zzz')));
      }
      final mismatch = GoogleAccountMismatchException(expected: 'a@example.com', actual: 'b@example.com');
      expect(describeSyncError(context, '$mismatch'), describeError(context, mismatch));
      expect(describeError(context, mismatch), allOf(contains('a@example.com'), contains('b@example.com')));
    }
  });
}
