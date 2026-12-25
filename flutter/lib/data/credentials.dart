import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Storage for secrets (CalDAV passwords): Keychain on iOS, Keystore-backed
/// encrypted storage on Android.
abstract class CredentialStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);

  static String caldavPasswordKey(String sourceId) => 'caldav-password:$sourceId';
}

class SecureCredentialStore implements CredentialStore {
  const SecureCredentialStore();

  /// Also readable while the iPhone is locked, once it was unlocked after a
  /// restart: that is when calendars are refreshed in the background.
  static const _storage = FlutterSecureStorage(
      iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock));

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class InMemoryCredentialStore implements CredentialStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}
