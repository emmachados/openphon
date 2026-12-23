import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/audio/playback_service.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart';
import 'package:openphon/src/ui/analysis/tier_view.dart';

import 'analysis_harness.dart' hide FakeSound;
import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';
import 'support/home_harness.dart';

class _Session extends AnalysisController {
  _Session(super.recording) : super(trackLoader: FakeTrackLoader());

  final _playback = FakePlayback();
  @override
  PlaybackService get playback => _playback;
  @override
  void requestEnvelope(int buckets) {}
  @override
  void requestSpectrogram(int px) {}
}

const _phone = Size(412, 900);
const _question = 'Save annotation changes?';

/// Every TextGrid has one interval, and its file holds the label alone.
void main() {
  final home = HomeHarness();
  late _Session session;

  File grid(String name) => File(home.lib('recordings/$name.TextGrid'));
  File draft(String name) => File(home.lib('recordings/$name.draft.TextGrid'));
  String label() => (session.annotation!.doc.tiers.single as IntervalTierModel)
      .intervals
      .single
      .text;
  bool shown(String text) => find.text(text).evaluate().isNotEmpty;
  final field = find.descendant(
    of: find.byType(TierView),
    matching: find.byType(TextField),
  );

  Future<void> openTake(
    WidgetTester tester, {
    TargetPlatform platform = TargetPlatform.android,
    Size size = _phone,
  }) async {
    home.bridge
      ..loadSound = ((_) => FakeSound())
      ..readTextGrid = ((path) =>
          textGrid(['phones'], label: File(path).readAsStringSync()))
      ..writeTextGrid = ((path, data) =>
          File(path).writeAsStringSync(data.tiers.single.texts.single));
    for (final name in ['take', 'other']) {
      await home.add(tester, name, wav: silentWav(frames: 16000), grid: 'a');
    }
    await home.start(
      tester,
      size: size,
      platform: platform,
      controller: (r) => session = _Session(r),
    );
    await tester.tap(find.text('take'));
    await pumpUntil(
      tester,
      () => find.byType(TierView).evaluate().isNotEmpty && session.pitchReady,
    );
    await tester.pumpAndSettle();
  }

  Future<void> openLabel(WidgetTester tester) async {
    final strip = tester.getRect(find.byType(TierView));
    final at = Offset(
      (strip.left + kFreqAxisWidth + strip.right) / 2,
      strip.top + kTierHeight / 2,
    );
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(field, findsOneWidget);
  }

  Future<void> typeLabel(WidgetTester tester, String text) async {
    await openLabel(tester);
    await tester.enterText(field, text);
    await tester.pump();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await home.settleIo(tester);
    await tester.pumpAndSettle();
  }

  void lifecycle(WidgetTester tester, List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);

  testWidgets('Back asks about the label being typed', (tester) async {
    await openTake(tester);
    await typeLabel(tester, 'casa');
    await back(tester);
    expect(shown(_question), isTrue);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(label(), 'casa');

    await back(tester);
    await tester.tap(find.text('Save'));
    await home.settleIo(tester);
    expect(grid('take').readAsStringSync(), 'casa');
    expect(find.byType(TierView), findsNothing);
    await home.finish(tester);
  });

  for (final (typed, composing) in [
    ('señ', const TextRange(start: 2, end: 3)),
    ('allá', const TextRange(start: 0, end: 4)),
  ]) {
    testWidgets('«$typed» is kept whole while it is composed', (tester) async {
      await openTake(tester);
      await openLabel(tester);
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: typed,
          selection: TextSelection.collapsed(offset: typed.length),
          composing: composing,
        ),
      );
      await tester.pump();
      await back(tester);
      await tester.tap(find.text('Save'));
      await home.settleIo(tester);
      expect(grid('take').readAsStringSync(), typed);
      await home.finish(tester);
    });
  }

  testWidgets('Escape discards what was typed', (tester) async {
    await openTake(tester);
    await typeLabel(tester, 'casa');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(field, findsNothing);
    expect(label(), 'a');
    await back(tester);
    expect(shown(_question), isFalse);
    expect(find.byType(TierView), findsNothing);
    expect(grid('take').readAsStringSync(), 'a');
    await home.finish(tester);
  });

  testWidgets('a label left as it was changes nothing', (tester) async {
    await openTake(tester);
    await typeLabel(tester, 'a');
    lifecycle(tester, const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await home.settleIo(tester);
    expect(session.annotation!.dirty, isFalse);
    expect(draft('take').existsSync(), isFalse);
    await openLabel(tester);
    await back(tester);
    expect(shown(_question), isFalse);
    expect(find.byType(TierView), findsNothing);
    await home.finish(tester);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name}: the draft has the label being typed when '
        'the app is left', (tester) async {
      await openTake(tester, platform: platform);
      await typeLabel(tester, 'casa');
      lifecycle(tester, const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await home.settleIo(tester);
      expect(draft('take').readAsStringSync(), 'casa');
      expect(grid('take').readAsStringSync(), 'a');
      lifecycle(tester, const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await home.finish(tester);
    });
  }

  testWidgets('a keyboard closed by the system commits the label', (
    tester,
  ) async {
    await openTake(tester, platform: TargetPlatform.iOS);
    await typeLabel(tester, 'casa');
    tester.testTextInput.closeConnection();
    await tester.pump();
    await tester.pump();
    expect(field, findsNothing);
    expect(label(), 'casa');
    await home.finish(tester);
  });

  testWidgets('another tab keeps the label being typed', (tester) async {
    await openTake(tester);
    await typeLabel(tester, 'casa');
    await openTab(tester, 'Annotate');
    expect(label(), 'casa');
    await home.finish(tester);
  });

  testWidgets('another recording asks about the label being typed', (
    tester,
  ) async {
    await openTake(tester, size: const Size(1400, 900));
    await typeLabel(tester, 'casa');
    // As a screen reader does, without touching the screen.
    tester.widget<ListTile>(home.tile('other')).onTap!();
    await home.settleIo(tester);
    await tester.pumpAndSettle();
    expect(shown(_question), isTrue);
    await tester.tap(find.text('Save'));
    await home.settleIo(tester);
    expect(grid('take').readAsStringSync(), 'casa');
    expect(grid('other').readAsStringSync(), 'a');
    expect(session.recording.name, 'other');
    expect(label(), 'a');
    await home.finish(tester);
  });

  testWidgets('turning the phone keeps the label being typed', (tester) async {
    await openTake(tester);
    await typeLabel(tester, 'casa');
    for (final size in [_phone.flipped, _phone]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'casa');
    }
    await back(tester);
    await tester.tap(find.text('Save'));
    await home.settleIo(tester);
    expect(grid('take').readAsStringSync(), 'casa');
    await home.finish(tester);
  });
}
