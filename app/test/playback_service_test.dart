import 'package:audioplayers/audioplayers.dart'
    show AndroidAudioFocus, AudioPlayer;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/audio/playback_service.dart';

import 'support/fake_audioplayers.dart';

const _ms = Duration(milliseconds: 1);

/// Advances the clock without frames, which would start the plugin's polling.
Future<void> _advance(WidgetTester tester, int ms) =>
    tester.binding.delayed(_ms * ms);

Future<void> _dispose(WidgetTester tester, PlaybackService s) =>
    settle(tester, s.dispose());

/// Tolerance for the time that a test step takes.
Matcher _near(int ms) =>
    allOf(greaterThanOrEqualTo(_ms * ms), lessThan(_ms * (ms + 250)));

void main() {
  late FakeAudioplayers audio;

  // The plugin's global scope is static: created here, outside the fake zone of
  // any test.
  setUpAll(() async {
    FakeAudioplayers().install();
    await AudioPlayer.global.ensureInitialized();
  });

  setUp(() {
    audio = FakeAudioplayers()..install();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    audio.uninstall();
  });

  Future<PlaybackService> loaded(
    WidgetTester tester, {
    Duration? fallback,
  }) async {
    final s = PlaybackService();
    await settle(
      tester,
      s.load('/library/recordings/take.wav', fallbackDuration: fallback),
    );
    return s;
  }

  testWidgets('load leaves the playhead at zero', (tester) async {
    audio.durationMs = 2500;
    final s = await loaded(tester);
    final source = audio.callsOf('setSourceUrl').single.arguments as Map;
    expect(source['url'], '/library/recordings/take.wav');
    expect(source['isLocal'], isTrue);
    expect(s.duration, _ms * 2500);
    expect(s.position.value, Duration.zero);
    expect(s.playing.value, isFalse);
    await _dispose(tester, s);
  });

  testWidgets('the source is kept at the end', (tester) async {
    audio.durationMs = 300;
    final s = await loaded(tester);
    var ends = 0;
    s.onFinished = () => ends++;
    expect(
      (audio.callsOf('setReleaseMode').single.arguments as Map)['releaseMode'],
      'ReleaseMode.stop',
    );
    await s.play();
    audio.positionMs = 300;
    await _advance(tester, 450);
    expect((s.playing.value, ends), (false, 1));
    await s.play(from: Duration.zero, until: _ms * 100);
    await s.pause();
    expect(ends, 1);
    await _dispose(tester, s);
  });

  testWidgets('a missing duration falls back to the decoded one', (
    tester,
  ) async {
    audio.durationMs = null;
    final missing = await loaded(tester, fallback: _ms * 1500);
    expect(missing.duration, _ms * 1500);
    audio.durationMs = 0;
    final zero = await loaded(tester, fallback: _ms * 700);
    expect(zero.duration, _ms * 700);
    audio.durationMs = 900;
    final reported = await loaded(tester, fallback: _ms * 700);
    expect(reported.duration, _ms * 900);
    await _dispose(tester, missing);
    await _dispose(tester, zero);
    await _dispose(tester, reported);
  });

  testWidgets('Android playback does not request audio focus', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final s = await loaded(tester);
    debugDefaultTargetPlatformOverride = null;
    final context = audio.callsOf('setAudioContext').single.arguments as Map;
    expect(context['audioFocus'], AndroidAudioFocus.none.value);
    expect(
      audio.methods.toList().indexOf('setAudioContext'),
      lessThan(audio.methods.toList().indexOf('setSourceUrl')),
    );
    await _dispose(tester, s);
  });

  testWidgets('iOS playback leaves the audio context alone', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final s = await loaded(tester);
    debugDefaultTargetPlatformOverride = null;
    expect(audio.callsOf('setAudioContext'), isEmpty);
    await _dispose(tester, s);
  });

  testWidgets('the rate is clamped and kept for new sources', (tester) async {
    final s = PlaybackService();
    await settle(tester, s.setRate(0.1));
    expect(s.rate.value, 0.25);
    await s.setRate(3);
    expect(s.rate.value, 2.0);
    await s.setRate(0.5);
    await settle(tester, s.load('/a.wav'));
    final rates = audio
        .callsOf('setPlaybackRate')
        .map((c) => (c.arguments as Map)['playbackRate'])
        .toList();
    expect(rates, [0.25, 2.0, 0.5, 0.5]);
    final calls = audio.methods.toList();
    expect(
      calls.lastIndexOf('setPlaybackRate'),
      greaterThan(calls.indexOf('setSourceUrl')),
    );
    await _dispose(tester, s);
  });

  testWidgets('a rate change mid-play keeps the playhead continuous', (
    tester,
  ) async {
    final s = await loaded(tester);
    await s.play(from: _ms * 800);
    await _advance(tester, 32);
    final before = s.position.value;
    await s.setRate(0.5);
    expect(
      (audio.callsOf('setPlaybackRate').single.arguments
          as Map)['playbackRate'],
      0.5,
    );
    await _advance(tester, 32);
    expect(s.position.value, greaterThanOrEqualTo(before));
    expect(s.position.value, lessThan(before + _ms * 250));
    expect(s.playing.value, isTrue);
    await s.pause();
    await _dispose(tester, s);
  });

  testWidgets('normal rate is not re-sent when a source loads', (tester) async {
    final s = await loaded(tester);
    expect(audio.callsOf('setPlaybackRate'), isEmpty);
    await _dispose(tester, s);
  });

  testWidgets('play from a position seeks there and starts the plugin', (
    tester,
  ) async {
    final s = await loaded(tester);
    await s.play(from: _ms * 500);
    expect((audio.callsOf('seek').single.arguments as Map)['position'], 500);
    expect(audio.callsOf('resume'), hasLength(1));
    expect(s.playing.value, isTrue);
    expect(s.position.value, _ms * 500);
    await _advance(tester, 48);
    expect(s.playing.value, isTrue);
    expect(s.position.value, _near(500));
    await s.pause();
    await _dispose(tester, s);
  });

  testWidgets('play without a position continues from the playhead', (
    tester,
  ) async {
    final s = await loaded(tester);
    await s.seek(_ms * 1200);
    expect(s.position.value, _ms * 1200);
    await s.play();
    expect(audio.callsOf('seek'), hasLength(1));
    await _advance(tester, 32);
    expect(s.position.value, _near(1200));
    await s.pause();
    await _dispose(tester, s);
  });

  testWidgets('each resync re-anchors the playhead on the plugin position', (
    tester,
  ) async {
    final s = await loaded(tester);
    await s.play(from: Duration.zero);
    audio.positionMs = 1500;
    await _advance(tester, 400);
    await _advance(tester, 16);
    expect(s.position.value, _near(1500));
    await s.pause();
    await _dispose(tester, s);
  });

  testWidgets('pause stops the plugin and freezes the playhead', (
    tester,
  ) async {
    final s = await loaded(tester);
    await s.play(from: _ms * 300);
    await s.pause();
    expect(audio.callsOf('pause'), hasLength(1));
    expect(s.playing.value, isFalse);
    final frozen = s.position.value;
    audio.positionMs = 1800;
    await _advance(tester, 1000);
    expect(s.position.value, frozen);
    expect(s.playing.value, isFalse);
    await _dispose(tester, s);
  });

  testWidgets('resume after pause starts from the paused playhead', (
    tester,
  ) async {
    final s = await loaded(tester);
    await s.play(from: _ms * 300);
    audio.positionMs = 900;
    await _advance(tester, 416);
    await s.pause();
    final paused = s.position.value;
    expect(paused, _near(900));
    await s.play();
    expect(audio.callsOf('seek'), hasLength(1));
    expect(audio.callsOf('resume'), hasLength(2));
    await _advance(tester, 16);
    expect(s.position.value, greaterThanOrEqualTo(paused));
    expect(s.position.value, lessThan(paused + _ms * 250));
    await s.pause();
    await _dispose(tester, s);
  });

  testWidgets('a selection stops at its end', (tester) async {
    final s = await loaded(tester);
    await s.play(from: _ms * 1000, until: _ms * 1400);
    audio.positionMs = 1450;
    await _advance(tester, 400);
    await _advance(tester, 16);
    expect(s.playing.value, isFalse);
    expect(audio.callsOf('pause'), hasLength(1));
    expect(s.position.value, _ms * 1400);
    final calls = audio.calls.length;
    await _advance(tester, 1000);
    expect(audio.calls.length, calls);
    await _dispose(tester, s);
  });

  testWidgets('a looped selection returns to its start until paused', (
    tester,
  ) async {
    final s = await loaded(tester);
    await s.play(from: _ms * 1000, until: _ms * 1400, loop: true);
    audio.positionMs = 1450;
    await _advance(tester, 400);
    await _advance(tester, 16);
    expect(s.playing.value, isTrue);
    expect(audio.callsOf('pause'), isEmpty);
    expect(audio.callsOf('seek').map((c) => (c.arguments as Map)['position']), [
      1000,
      1000,
    ]);
    expect(s.position.value, _near(1000));
    await s.pause();
    expect(s.playing.value, isFalse);
    await s.play(from: _ms * 1000, until: _ms * 1400);
    audio.positionMs = 1450;
    await _advance(tester, 416);
    expect(s.playing.value, isFalse, reason: 'loop applies to one call only');
    expect(s.position.value, _ms * 1400);
    await _dispose(tester, s);
  });

  testWidgets('loop without an end stops with the file', (tester) async {
    audio.durationMs = 2000;
    final s = await loaded(tester);
    await s.play(from: _ms * 100, loop: true);
    audio.positionMs = 2100;
    await _advance(tester, 416);
    expect(s.playing.value, isFalse);
    expect(audio.callsOf('seek'), hasLength(1));
    await _dispose(tester, s);
  });

  testWidgets('the end of the file stops tracking', (tester) async {
    audio.durationMs = 2000;
    final s = await loaded(tester);
    await s.play(from: Duration.zero);
    audio.positionMs = 2100;
    await _advance(tester, 400);
    await _advance(tester, 16);
    expect(s.playing.value, isFalse);
    expect(s.position.value, _ms * 2000);
    expect(audio.callsOf('pause'), isEmpty);
    await _dispose(tester, s);
  });

  testWidgets('positions beyond a known duration are clamped to it', (
    tester,
  ) async {
    audio.durationMs = 2000;
    final s = await loaded(tester);
    await s.seek(_ms * 3000);
    expect(s.position.value, _ms * 2000);
    await _dispose(tester, s);
  });

  testWidgets('a resync without a plugin position keeps interpolating', (
    tester,
  ) async {
    final s = await loaded(tester);
    await s.play(from: _ms * 200);
    audio.positionMs = null;
    await _advance(tester, 416);
    expect(s.playing.value, isTrue);
    expect(s.position.value, _near(200));
    await s.pause();
    await _dispose(tester, s);
  });

  testWidgets('a plugin that refuses to start leaves playback stopped', (
    tester,
  ) async {
    final s = await loaded(tester);
    audio.failures['resume'] = PlatformException(code: 'no_output');
    await expectLater(
      s.play(from: _ms * 200),
      throwsA(isA<PlatformException>()),
    );
    expect(s.playing.value, isFalse);
    final calls = audio.calls.length;
    await _advance(tester, 1000);
    expect(audio.calls.length, calls, reason: 'no tracking timers started');
    audio.failures.clear();
    await _dispose(tester, s);
  });

  testWidgets('a source the plugin cannot open fails the load', (tester) async {
    audio.failures['setSourceUrl'] = PlatformException(code: 'unsupported');
    final s = PlaybackService();
    // After the plugin's preparation timeout.
    await expectLater(
      settle(tester, s.load('/bad.wav'), step: const Duration(seconds: 1)),
      throwsA(isA<PlatformException>()),
    );
    audio.failures.clear();
    await _dispose(tester, s);
  });

  testWidgets('dispose while playing stops the timers and releases the '
      'player', (tester) async {
    final s = await loaded(tester);
    await s.play(from: Duration.zero);
    await _dispose(tester, s);
    expect(audio.methods, containsAllInOrder(['release', 'dispose']));
    final calls = audio.calls.length;
    await _advance(tester, 1000);
    expect(audio.calls.length, calls);
  });
}
