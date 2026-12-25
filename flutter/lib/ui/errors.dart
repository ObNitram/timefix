import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:google_sign_in/google_sign_in.dart' show GoogleSignInException, GoogleSignInExceptionCode;
import 'package:googleapis/calendar/v3.dart' show DetailedApiRequestError;

import '../data/caldav/caldav_client.dart';
import '../data/google/google_calendar_service.dart';
import '../data/recurrence_scope.dart';
import 'format.dart';

/// What went wrong, as far as the user is concerned.
enum ErrorKind {
  /// No connection, or no answer from the server.
  offline,
  timeout,

  /// The server's identity could not be verified.
  certificate,

  /// Address without https, refused by the system or the app.
  insecure,

  /// Wrong user name or password.
  auth,
  forbidden,
  notFound,

  /// Changed by someone else in the meantime.
  conflict,
  tooLarge,
  tooManyRequests,
  storageFull,

  /// The server failed.
  server,

  /// The server refused the request for another reason.
  rejected,

  /// The answer is not a calendar.
  notACalendar,
  invalidUrl,
  readOnly,

  /// Google asks to sign in again.
  googleSignIn,
  googleUnavailable,

  /// Stopped by the user.
  cancelled,
  unknown,
}

ErrorKind classifyError(Object e) => switch (e) {
      CalDavAuthException() => ErrorKind.auth,
      CalDavConflictException() => ErrorKind.conflict,
      CalDavException(:final statusCode?) => _kindOfStatus(statusCode),
      ReadOnlyCalendarException() => ErrorKind.readOnly,
      GoogleAuthRequiredException() => ErrorKind.googleSignIn,
      GoogleSignInException(code: GoogleSignInExceptionCode.canceled) => ErrorKind.cancelled,
      GoogleSignInException() => ErrorKind.googleUnavailable,
      DetailedApiRequestError(:final status?) => _kindOfStatus(status),
      TlsException() => ErrorKind.certificate,
      SocketException() => ErrorKind.offline,
      TimeoutException() => ErrorKind.timeout,
      InsecureUrlException() => ErrorKind.insecure,
      _ => classifyErrorText('$e'),
    };

ErrorKind _kindOfStatus(int status) => switch (status) {
      401 => ErrorKind.auth,
      403 || 423 => ErrorKind.forbidden,
      404 || 410 => ErrorKind.notFound,
      408 || 504 => ErrorKind.timeout,
      412 => ErrorKind.conflict,
      413 => ErrorKind.tooLarge,
      429 => ErrorKind.tooManyRequests,
      507 => ErrorKind.storageFull,
      >= 500 => ErrorKind.server,
      _ => ErrorKind.rejected,
    };

/// The error of the last synchronisation is stored as text, and network
/// errors are often wrapped in other exceptions that only keep their text.
ErrorKind classifyErrorText(String text) {
  final t = text.toLowerCase();
  bool has(List<String> words) => words.any(t.contains);
  if (has(const ['insecure http', 'cleartext', 'https is required'])) return ErrorKind.insecure;
  if (has(const ['handshakeexception', 'certificate', 'tlsexception'])) return ErrorKind.certificate;
  if (has(const ['timeoutexception', 'timed out'])) return ErrorKind.timeout;
  if (has(const [
    'socketexception',
    'failed host lookup',
    'network is unreachable',
    'connection refused',
    'connection reset',
    'connection closed',
    'connection failed',
    'no route to host',
  ])) {
    return ErrorKind.offline;
  }
  if (has(const ['google authorization required'])) return ErrorKind.googleSignIn;
  final status = RegExp(r'(?:\b(?:http|propfind|report|put|delete|get|post|proppatch|mkcalendar|status:?)\s+|\()([1-5]\d\d)\b')
      .firstMatch(t);
  if (status != null) return _kindOfStatus(int.parse(status.group(1)!));
  if (has(const ['invalid url'])) return ErrorKind.invalidUrl;
  if (has(const ['read only', 'read-only'])) return ErrorKind.readOnly;
  if (has(const [
    'no caldav service',
    'no calendar home',
    'invalid xml',
    'too many redirects',
    'xmlparserexception',
    'formatexception',
    'vcalendar',
    'icalendar',
  ])) {
    return ErrorKind.notACalendar;
  }
  return ErrorKind.unknown;
}

String _message(BuildContext context, ErrorKind kind) {
  final l10n = context.l10n;
  return switch (kind) {
    ErrorKind.offline => l10n.errorOffline,
    ErrorKind.timeout => l10n.errorTimeout,
    ErrorKind.certificate => l10n.errorCertificate,
    ErrorKind.insecure => l10n.errorInsecure,
    ErrorKind.auth => l10n.caldavAuthError,
    ErrorKind.forbidden => l10n.errorForbidden,
    ErrorKind.notFound => l10n.errorNotFound,
    ErrorKind.conflict => l10n.conflictError,
    ErrorKind.tooLarge => l10n.errorTooLarge,
    ErrorKind.tooManyRequests => l10n.errorTooManyRequests,
    ErrorKind.storageFull => l10n.errorStorageFull,
    ErrorKind.server => l10n.errorServer,
    ErrorKind.rejected => l10n.errorRejected,
    ErrorKind.notACalendar => l10n.errorNotACalendar,
    ErrorKind.invalidUrl => l10n.invalidUrl,
    ErrorKind.readOnly => l10n.errorReadOnly,
    ErrorKind.googleSignIn => l10n.googleReconnect,
    ErrorKind.googleUnavailable => l10n.errorGoogleUnavailable,
    ErrorKind.cancelled => l10n.errorCancelled,
    ErrorKind.unknown => l10n.errorUnknown,
  };
}

/// User-facing message for an exception. Never its raw text, which is
/// technical and in English.
String describeError(BuildContext context, Object e) => switch (e) {
      GoogleAccountLimitException(:final connected) => context.l10n.googleAccountLimitError(connected),
      GoogleAccountMismatchException(:final actual, :final expected) =>
        context.l10n.googleAccountMismatchError(actual, expected),
      InsecureUrlException(:final host) => context.l10n.insecureUrlError(host),
      CalDavRedirectException(:final target) => context.l10n.serverRedirectError('$target'),
      SeriesCannotFollowException() => context.l10n.errorSeriesCannotFollow,
      WrongPasswordException() => context.l10n.wrongCurrentPassword,
      PasswordRejectedException(:final reason) =>
        context.l10n.passwordRejectedError(reason ?? '').trim(),
      _ => _message(context, classifyError(e)),
    };

/// User-facing message for the stored error of a synchronisation
/// (`CalendarSource.lastError`).
String describeSyncError(BuildContext context, String error) {
  final mismatch = RegExp(r'^Signed in to Google as (.+) instead of (.+)$').firstMatch(error);
  if (mismatch != null) {
    return context.l10n.googleAccountMismatchError(mismatch.group(1)!, mismatch.group(2)!);
  }
  final kind = classifyErrorText(error);
  return kind == ErrorKind.auth ? context.l10n.errorSavedPassword : _message(context, kind);
}
