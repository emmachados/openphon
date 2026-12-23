import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/data/storage_privacy.dart' show storageChannel;
import 'package:path/path.dart' as p;

import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';
import 'support/home_harness.dart';

void main() {
  final home = HomeHarness();

  /// What reached the system, in order.
  final calls = <String>[];

  /// Answers to the save dialogs: the name of the file, or null for cancelled.
  final answers = <Object?>[];

  /// Answer of the share sheet: the app chosen, or an empty text.
  var shareAnswer = '';

  /// Origin of the last share sheet, on iPad.
  late Rect shareOrigin;

  setUp(() {
    calls.clear();
    answers.clear();
    shareAnswer = 'dev.fluttercommunity.plus/share/unavailable';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method != 'saveDocument') {
        calls.add(call.method);
        return null;
      }
      final args = call.arguments as Map;
      expect(p.basename(args['path'] as String), args['name']);
      calls.add('save ${args['name']}');
      final answer = answers.removeAt(0);
      if (answer is Exception) throw answer;
      return answer;
    });
    messenger.setMockMethodCallHandler(shareChannel, (call) async {
      final args = call.arguments as Map;
      final paths = (args['paths'] as List).cast<String>();
      shareOrigin = Rect.fromLTWH(
        args['originX'] as double,
        args['originY'] as double,
        args['originWidth'] as double,
        args['originHeight'] as double,
      );
      calls.add('share ${paths.map(p.basename).join(', ')}');
      expect(paths.every((f) => File(f).existsSync()), isTrue);
      return shareAnswer;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(storageChannel, null);
      messenger.setMockMethodCallHandler(shareChannel, null);
    });
  });

  Future<void> export(WidgetTester tester, TargetPlatform platform) async {
    await home.add(tester, 'take', wav: silentWav(), grid: 'grid');
    await home.start(tester, platform: platform);
    await home.tileMenu(tester, 'take', 'Export WAV + TextGrid…');
  }

  Future<void> choose(WidgetTester tester, String option) async {
    await home.waitFor(tester, option);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(option));
    await tester.pump();
  }

  for (final (answer, saved, asked) in [
    (
      ['take.wav', 'take (1).TextGrid'],
      'Files saved: take.wav, take (1).TextGrid',
      2,
    ),
    (['take.wav', null], 'File saved: take.wav', 2),
    ([null], null, 1),
  ]) {
    testWidgets('on Android an export can be saved: dialogs answered $answer', (
      tester,
    ) async {
      answers.addAll(answer);
      await export(tester, TargetPlatform.android);
      await choose(tester, 'Save to this device…');
      await pumpUntil(tester, () => answers.isEmpty);
      await home.settleIo(tester);
      expect(calls, ['save take.wav', 'save take.TextGrid'].take(asked));
      expect(
        find.byType(SnackBar),
        saved == null ? findsNothing : findsOneWidget,
      );
      if (saved != null) expect(find.text(saved), findsOneWidget);
      expect(leftExports(home.root.path), isEmpty);
      await home.finish(tester);
    });
  }

  testWidgets('a file that could not be saved is reported', (tester) async {
    answers.add(PlatformException(code: 'save_failed', message: 'no space'));
    await export(tester, TargetPlatform.android);
    await choose(tester, 'Save to this device…');
    await home.waitFor(tester, 'Export failed: no space');
    expect(leftExports(home.root.path), isEmpty);
    await home.finish(tester);
  });

  testWidgets('on Android it can be shared, or neither', (tester) async {
    await export(tester, TargetPlatform.android);
    await choose(tester, 'Share…');
    await pumpUntil(tester, () => calls.isNotEmpty);
    expect(calls, ['share take.wav, take.TextGrid']);
    calls.clear();
    await tester.pumpAndSettle();
    await home.tileMenu(tester, 'take', 'Export WAV + TextGrid…');
    await home.waitFor(tester, 'Share…');
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await home.settleIo(tester);
    expect(find.text('Share…'), findsNothing);
    expect(calls, isEmpty);
    expect(leftExports(home.root.path), isEmpty);
    await home.finish(tester);
  });

  for (final (answer, kept) in [('', 0), ('com.example.mail', 1)]) {
    testWidgets(
      'iOS exports ${kept == 0 ? 'go when the sheet is dismissed' : 'stay for the chosen app'}',
      (tester) async {
        shareAnswer = answer;
        await export(tester, TargetPlatform.iOS);
        await pumpUntil(tester, () => calls.isNotEmpty);
        expect(calls, ['share take.wav, take.TextGrid']);
        await home.settleIo(tester);
        expect(leftExports(home.root.path), hasLength(kept));
        await home.finish(tester);
      },
    );
  }

  testWidgets('the popover of an iPad has room on every side', (tester) async {
    const screen = Size(834, 1210);
    await home.add(tester, 'take', wav: silentWav(), grid: 'grid');
    await home.start(tester, size: screen, platform: TargetPlatform.iOS);
    await home.tileMenu(tester, 'take', 'Export WAV + TextGrid…');
    await pumpUntil(tester, () => calls.isNotEmpty);
    expect(shareOrigin.isEmpty, isFalse);
    expect(
      (Offset.zero & screen).deflate(400).contains(shareOrigin.center),
      isTrue,
    );
    expect(shareOrigin.longestSide, lessThan(50));
    await home.settleIo(tester);
    await home.finish(tester);
  });

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.windows,
  ]) {
    testWidgets('a denied microphone leads to the system settings on '
        '${platform.name}', (tester) async {
      home.recorder.permission = false;
      await home.start(tester, platform: platform);
      await tester.tap(find.byIcon(Icons.mic));
      await home.waitFor(tester, 'Microphone permission denied');
      await tester.pumpAndSettle();
      final action = find.text('System settings');
      if (platform == TargetPlatform.windows) {
        expect(action, findsNothing);
      } else {
        await tester.tap(action);
        await tester.pump();
        expect(calls, ['openAppSettings']);
      }
      await home.finish(tester);
    });
  }

  testWidgets('the notice of a denied microphone goes away', (tester) async {
    home.recorder.permission = false;
    await home.start(tester, platform: TargetPlatform.android);
    await tester.tap(find.byIcon(Icons.mic));
    await home.waitFor(tester, 'Microphone permission denied');
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byType(SnackBar), findsNothing);
    await home.finish(tester);
  });
}
