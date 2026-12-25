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
  RefreshHandshake._(this._name, this._port) {
    _port.listen((request) async {
      final [reply as SendPort, message] = request as List<Object?>;
      reply.send(null);
      _waiting.add(reply);
      // The system may destroy this isolate without closing anything.
      Isolate.current.addOnExitListener(reply, response: false);
      Object answer = true;
      try {
        await (await _onAsk.future)(message);
      } catch (e) {
        answer = '$e';
      }
      Isolate.current.removeOnExitListener(reply);
      if (_waiting.remove(reply)) reply.send(answer);
    });
  }

  /// The app, which does the work itself while it is running.
  static const app = 'timefix.app';

  /// The background task at work.
  static const job = 'timefix.refresh';

  final String _name;
  final ReceivePort _port;
  final _onAsk = Completer<Future<void> Function(Object? message)>();

  /// Those not answered yet.
  final _waiting = <SendPort>{};

  /// Takes [name]. Those asking for it wait for [serve].
  static RefreshHandshake reserve(String name) {
    // A mapping may be left by an isolate that was killed.
    IsolateNameServer.removePortNameMapping(name);
    return reserveUnlessTaken(name)!;
  }

  /// Like [reserve], but null when another isolate has this [name].
  static RefreshHandshake? reserveUnlessTaken(String name) {
    final port = ReceivePort();
    if (IsolateNameServer.registerPortWithName(port.sendPort, name)) return RefreshHandshake._(name, port);
    port.close();
    return null;
  }

  /// Answers with [onAsk], until [close].
  void serve(Future<void> Function(Object? message) onAsk) => _onAsk.complete(onAsk);

  /// Frees the name. Those not answered yet are told that nobody is there any
  /// more.
  void close() {
    if (IsolateNameServer.lookupPortByName(_name) == _port.sendPort) {
      IsolateNameServer.removePortNameMapping(_name);
    }
    _port.close();
    for (final reply in _waiting) {
      Isolate.current.removeOnExitListener(reply);
      reply.send(false);
    }
    _waiting.clear();
  }

  /// Asks [name] and waits until it is done. False when nobody is there, or
  /// has left before the end. Fails when the other one did, or is not done
  /// after [timeout].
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
    final done = Completer<Object?>();
    port.listen((answer) => received.isCompleted ? done.complete(answer) : received.complete());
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
      final answer = await done.future.timeout(timeout);
      return answer is bool ? answer : throw StateError('$answer');
    } finally {
      port.close();
    }
  }
}
