import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/data/storage_privacy.dart' show storageChannel;
import 'package:record_platform_interface/record_platform_interface.dart';

import 'support/editor_screen.dart';
import 'support/fake_rust.dart';
import 'support/home_harness.dart';

void main() {
  final home = HomeHarness();
  setUpAll(loadRoboto);

  Rect screen(WidgetTester tester) => Offset.zero & tester.view.physicalSize;

  /// One Stop button, whole and on the screen.
  void expectStop(WidgetTester tester, String reason) {
    final stop = find.ancestor(
      of: find.byIcon(Icons.stop),
      matching: find.byWidgetPredicate(
        (w) => w is FloatingActionButton || w is FilledButton,
      ),
    );
    expect(stop, findsOneWidget, reason: reason);
    final box = tester.getRect(stop);
    expect(screen(tester).intersect(box), box, reason: '$reason: $box');
    expect(tester.takeException(), isNull, reason: reason);
  }

  for (final (language, width, scale) in [
    ('es', 320.0, 1.0),
    ('es', 320.0, 2.0),
    ('en', 320.0, 2.0),
    ('es', 360.0, 2.0),
    ('es', 411.0, 1.5),
  ]) {
    testWidgets('level and Stop fit $width dp, $language, text $scale', (
      tester,
    ) async {
      home.recorder
        ..take = silentWav()
        ..level = -0.3;
      await home.start(
        tester,
        size: Size(width, 700),
        language: language,
        textScale: scale,
      );
      await home.record(tester);
      await home.waitFor(tester, language == 'es' ? 'Saturación' : 'Clipping');
      expectStop(tester, 'clipping');
      home.recorder.states.add(RecordState.pause);
      await home.frames(tester);
      expectStop(tester, 'paused');
      await home.stop(tester);
      await home.finish(tester);
    });
  }

  testWidgets('Stop stays when a tablet is turned', (tester) async {
    home.recorder.take = silentWav();
    await home.add(tester, 'earlier', wav: silentWav());
    await home.start(tester, size: const Size(1280, 800));
    await tester.tap(find.text('earlier'));
    await home.frames(tester);
    await home.record(tester);
    expectStop(tester, 'landscape tablet');
    for (final size in const [
      Size(800, 1280),
      Size(780, 360),
      Size(320, 569),
    ]) {
      tester.view.physicalSize = size;
      await home.frames(tester);
      expectStop(tester, '$size');
    }
    await home.stop(tester);
    tester.view.physicalSize = const Size(1280, 800);
    await home.waitFor(tester, 'Recording 2');
    expect(await home.rows(tester), hasLength(2));
    await home.finish(tester);
  });

  for (final (size, scale, editor) in [
    (const Size(780, 360), 1.0, false),
    (const Size(780, 360), 1.0, true),
    (const Size(640, 360), 2.0, true),
    (const Size(320, 568), 2.0, false),
    (const Size(320, 568), 2.0, true),
  ]) {
    testWidgets(
      'an interruption is explained on $size, text $scale${editor ? ', editor open' : ''}',
      (tester) async {
        home.recorder.take = silentWav();
        await home.add(tester, 'earlier', wav: silentWav());
        await home.start(
          tester,
          size: size,
          language: 'es',
          textScale: scale,
          padding: const EdgeInsets.symmetric(vertical: 24),
          controller: (_) => longRecording(),
        );
        await home.record(tester);
        if (editor) {
          await tester.tap(find.text('earlier'));
          await home.frames(tester);
        }
        final notice = find.textContaining('ha interrumpido la grabación');
        expect(notice, findsNothing);
        home.recorder.states.add(RecordState.pause);
        await home.frames(tester);
        for (var minute = 0; minute < 3; minute++) {
          await tester.pump(const Duration(minutes: 1));
          expect(notice, findsOneWidget);
        }
        expect(screen(tester).overlaps(tester.getRect(notice)), isTrue);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expectStop(tester, 'interrupted');
        await home.stop(tester);
        expect(notice, findsNothing);
        await home.finish(tester);
      },
    );
  }

  testWidgets('the notification of a take says when it is paused', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final texts = <Object?>[];
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'updateRecordingNotification') {
        texts.add(call.arguments);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storageChannel, null));
    home.recorder.take = silentWav();
    await home.start(tester, platform: TargetPlatform.android);
    await home.record(tester);
    expect(texts, isEmpty);
    home.recorder.states
      ..add(RecordState.pause)
      ..add(RecordState.pause);
    await home.frames(tester);
    expect(texts, ['Recording paused']);
    await home.stop(tester);
    await home.finish(tester);
  });

  testWidgets('an interruption reported by iOS pauses the take', (
    tester,
  ) async {
    home.recorder.take = silentWav();
    await home.start(tester, platform: TargetPlatform.iOS);
    Future<void> interrupt() =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          storageChannel.name,
          storageChannel.codec.encodeMethodCall(
            const MethodCall('recordingInterrupted'),
          ),
          (_) {},
        );
    await interrupt();
    await home.record(tester);
    expect(find.text('Paused, stop'), findsNothing);
    await interrupt();
    await home.frames(tester);
    expect(find.text('Paused, stop'), findsOneWidget);
    await home.stop(tester);
    await home.finish(tester);
  });

  testWidgets('the bar says that the take is paused', (tester) async {
    home.recorder.take = silentWav();
    await home.add(tester, 'earlier', wav: silentWav());
    await home.start(tester);
    await home.record(tester);
    await tester.tap(find.text('earlier'));
    await home.frames(tester);
    home.recorder.states.add(RecordState.pause);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.text('Paused, stop'), findsOneWidget);
    await home.stop(tester);
    await home.finish(tester);
  });

  testWidgets('sideways the bar of a take keeps to one line', (tester) async {
    home.recorder.take = silentWav();
    await home.add(tester, 'earlier', wav: silentWav());
    await home.start(tester, size: const Size(780, 360));
    await home.record(tester);
    await tester.tap(find.text('earlier'));
    await home.frames(tester);
    final stop = tester.getRect(find.byIcon(Icons.stop));
    final level = tester.getRect(find.byType(LinearProgressIndicator));
    expect(level.bottom, greaterThan(stop.top));
    expect(level.right, lessThan(stop.left));
    await home.stop(tester);
    await home.finish(tester);
  });
}
