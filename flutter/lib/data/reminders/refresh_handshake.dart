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
      reply.send(null);
      _waiting.add(reply);
      String? failure;
      try {
        await onAsk(message);
      } catch (e) {
        failure = '$e';
      }
      if (_waiting.remove(reply)) reply.send(failure);
    });
  }

  /// The app, which does the work itself while it is running.
  static const app = 'timefix.app';

  /// The background refresh while it is working.
  static const job = 'timefix.refresh';

  final String _name;
  final ReceivePort _port;

  /// Those not answered yet.
  final _waiting = <SendPort>{};

  /// Answers those asking for [name] with [onAsk], until [close].
  static RefreshHandshake listen(String name, Future<void> Function(Object? message) onAsk) {
    final port = ReceivePort();
    // A mapping may be left by an isolate that was killed.
    IsolateNameServer.removePortNameMapping(name);
    IsolateNameServer.registerPortWithName(port.sendPort, name);
    return RefreshHandshake._(name, port, onAsk);
  }

  /// Like [listen], but null when another isolate has this [name].
  static RefreshHandshake? listenUnlessTaken(
      String name, Future<void> Function(Object? message) onAsk) {
    final port = ReceivePort();
    if (IsolateNameServer.registerPortWithName(port.sendPort, name)) {
      return RefreshHandshake._(name, port, onAsk);
    }
    port.close();
    return null;
  }

  void close() {
    if (IsolateNameServer.lookupPortByName(_name) == _port.sendPort) {
      IsolateNameServer.removePortNameMapping(_name);
    }
    _port.close();
  }

  /// Like [close], when the work will not be finished: those waiting for it
  /// are told so.
  void abandon() {
    close();
    for (final reply in _waiting) {
      reply.send('The other one was stopped');
    }
    _waiting.clear();
  }

  /// Asks [name] and waits until it is done. False when nobody is there. Fails
  /// when the other one did, or is not done after [timeout].
  ///
  /// [forgetIfGone]: frees the name when nobody answers, as an isolate that was
  /// killed could not do it.
  static Future<bool> ask(
    String name, {
    Object? message,
    required Duration timeout,
    Duration answerWithin = const Duration(seconds: 2),
    bool forgetIfGone = false,
  }) async {
    final other = IsolateNameServer.lookupPortByName(name);
    if (other == null) return false;
    final port = ReceivePort();
    final received = Completer<void>();
    final done = Completer<String?>();
    port.listen((answer) => received.isCompleted ? done.complete(answer as String?) : received.complete());
    try {
      other.send([port.sendPort, message]);
      // In small steps: both isolates may share a thread that was busy for
      // longer than that, and the answer is then about to come.
      const steps = 20;
      for (var i = 0; i < steps && !received.isCompleted; i++) {
        await received.future.timeout(answerWithin ~/ steps, onTimeout: () {});
      }
      if (!received.isCompleted) {
        if (forgetIfGone && IsolateNameServer.lookupPortByName(name) == other) {
          IsolateNameServer.removePortNameMapping(name);
        }
        return false;
      }
      final failure = await done.future.timeout(timeout);
      if (failure != null) throw StateError(failure);
      return true;
    } finally {
      port.close();
    }
  }
}
