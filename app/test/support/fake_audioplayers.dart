import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Replaces the native side of the audioplayers plugin on its channels. Loads
/// and seeks complete; positions and durations are set by the test.
class FakeAudioplayers {
  static const _players = MethodChannel('xyz.luan/audioplayers');
  static const _global = MethodChannel('xyz.luan/audioplayers.global');
  static const _globalEvents = EventChannel(
    'xyz.luan/audioplayers.global/events',
  );

  final calls = <MethodCall>[];

  /// Reply to `getDuration`, in milliseconds.
  int? durationMs = 2000;

  /// Reply to `getCurrentPosition`, in milliseconds; seeks move it.
  int? positionMs = 0;

  /// Methods that fail, with their errors.
  final failures = <String, Object>{};

  final _sinks = <String, MockStreamHandlerEventSink>{};

  TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void install() {
    _messenger.setMockMethodCallHandler(_global, (_) async => null);
    _messenger.setMockStreamHandler(
      _globalEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    _messenger.setMockMethodCallHandler(_players, _handle);
  }

  void uninstall() {
    _messenger.setMockMethodCallHandler(_players, null);
    _messenger.setMockMethodCallHandler(_global, null);
  }

  Iterable<String> get methods => calls.map((c) => c.method);

  List<MethodCall> callsOf(String method) =>
      calls.where((c) => c.method == method).toList();

  Future<Object?> _handle(MethodCall call) async {
    calls.add(call);
    final args = (call.arguments as Map).cast<String, Object?>();
    final id = args['playerId']! as String;
    final failure = failures[call.method];
    if (failure != null) throw failure;
    switch (call.method) {
      case 'create':
        _messenger.setMockStreamHandler(
          EventChannel('xyz.luan/audioplayers/events/$id'),
          MockStreamHandler.inline(
            onListen: (_, sink) {
              _sinks[id] = sink;
            },
            onCancel: (_) {
              _sinks.remove(id);
            },
          ),
        );
      case 'dispose':
        _messenger.setMockStreamHandler(
          EventChannel('xyz.luan/audioplayers/events/$id'),
          null,
        );
      case 'setSourceUrl':
        _sinks[id]?.success({'event': 'audio.onPrepared', 'value': true});
      case 'seek':
        positionMs = args['position']! as int;
        _sinks[id]?.success({'event': 'audio.onSeekComplete'});
      case 'getDuration':
        return durationMs;
      case 'getCurrentPosition':
        return positionMs;
    }
    return null;
  }
}

/// Completes [future] in a widget test when it needs both the fake clock and
/// the real event loop. Each round advances the clock by [step].
Future<T> settle<T>(
  WidgetTester tester,
  Future<T> future, {
  Duration step = Duration.zero,
}) async {
  var done = false;
  late T value;
  Object? error;
  StackTrace? trace;
  future.then(
    (v) {
      value = v;
      done = true;
    },
    onError: (Object e, StackTrace s) {
      error = e;
      trace = s;
      done = true;
    },
  );
  for (var i = 0; i < 200 && !done; i++) {
    await tester.binding.delayed(step);
    if (!done) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  }
  if (!done) fail('Operation did not complete.');
  if (error != null) Error.throwWithStackTrace(error!, trace!);
  return value;
}
