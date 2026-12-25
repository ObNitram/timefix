import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

/// Lets the app and the background refresh take turns.
///
/// Both run in the same process, in two isolates that cannot see each other's
/// memory: working at the same time would sync twice and schedule alerts from
/// an outdated state. The one that is busy or can do the work better listens
/// under a name; the other asks it first.
class RefreshHandshake {
  RefreshHandshake._(this._name, this._port, Future<void> Function(Object? message) onAsk) {
    _port.listen((request) async {
      final [reply as SendPort, message] = request as List<Object?>;
      reply.send(_received);
      try {
        await onAsk(message);
      } finally {
        reply.send(_done);
      }
    });
  }

  /// The app, which does the work itself while it is running.
  static const app = 'timefix.app';

  /// The background refresh while it is working.
  static const job = 'timefix.refresh';

  static const _received = 'received';
  static const _done = 'done';

  final String _name;
  final ReceivePort _port;

  /// Answers those asking for [name] with [onAsk], until [close].
  static RefreshHandshake listen(String name, Future<void> Function(Object? message) onAsk) {
    final port = ReceivePort();
    // A mapping may be left by an isolate that was killed.
    IsolateNameServer.removePortNameMapping(name);
    IsolateNameServer.registerPortWithName(port.sendPort, name);
    return RefreshHandshake._(name, port, onAsk);
  }

  void close() {
    if (IsolateNameServer.lookupPortByName(_name) == _port.sendPort) {
      IsolateNameServer.removePortNameMapping(_name);
    }
    _port.close();
  }

  /// Asks [name] and waits until it is done, at most [timeout]. False when
  /// nobody is there.
  static Future<bool> ask(
    String name, {
    Object? message,
    required Duration timeout,
    Duration answerWithin = const Duration(seconds: 2),
  }) async {
    final other = IsolateNameServer.lookupPortByName(name);
    if (other == null) return false;
    final port = ReceivePort();
    final answers = StreamIterator(port);
    try {
      other.send([port.sendPort, message]);
      if (!await answers.moveNext().timeout(answerWithin, onTimeout: () => false)) return false;
      await answers.moveNext().timeout(timeout, onTimeout: () => false);
      return true;
    } finally {
      port.close();
    }
  }
}
