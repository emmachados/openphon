import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;

import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';
import 'support/home_harness.dart';

void main() {
  final home = HomeHarness();

  testWidgets('an open menu keeps its recording', (tester) async {
    await home.add(tester, 'March', created: DateTime(2026, 3));
    await home.add(tester, 'January', created: DateTime(2026, 1));
    await home.start(tester);
    await home.tileMenu(tester, 'March');
    await home.add(tester, 'April', created: DateTime(2026, 4));
    await home.waitFor(tester, 'April');
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(find.text('Delete "March"?'), findsOneWidget);
    await home.finish(tester);
  });

  testWidgets('a filtered row never shows the figures of another', (
    tester,
  ) async {
    home.bridge.wavQuality = (path) => rust.QualityData(
      peakDbfs: -0.1,
      clippedPct: path.endsWith('a.wav') ? 7 : 0,
      estSnrDb: 34,
    );
    for (final (i, n) in ['a', 'b', 'c', 'd', 'e', 'f'].indexed) {
      await home.add(
        tester,
        n,
        created: DateTime(2026, 12, 20 - i),
        wav: silentWav(),
        grid: n == 'a' ? 'grid' : null,
      );
    }
    await home.start(tester);
    await home.waitFor(tester, '7.0%');
    await tester.enterText(find.byType(TextField), 'b');
    await tester.pump();
    expect(home.tile('b'), findsOneWidget);
    expect(find.textContaining('7.0%'), findsNothing);
    expect(find.byIcon(Icons.notes), findsNothing);
    await home.finish(tester);
  });

  testWidgets('a name is whole at the largest text size', (tester) async {
    const name = 'Grabación 2026-12-23 01:54';
    home.bridge.wavQuality = (_) =>
        const rust.QualityData(peakDbfs: -90, clippedPct: 0);
    await home.add(tester, name, wav: silentWav());
    await home.start(tester, size: const Size(402, 874), textScale: 3.1);
    await home.waitFor(tester, 'almost silent');
    expect(find.textContaining('kHz'), findsOneWidget);
    expect(find.textContaining(' kHz'), findsNothing);
    final text = tester.renderObject<RenderParagraph>(find.text(name));
    expect(text.didExceedMaxLines, isFalse);
    expect(text.size.width, greaterThan(250));
    await home.finish(tester);
  });

  testWidgets('recordings are decoded one at a time, and once', (tester) async {
    var running = 0, most = 0, decoded = 0;
    home.bridge.wavQuality = (path) async {
      decoded++;
      most = math.max(most, ++running);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      running--;
      return const rust.QualityData(peakDbfs: -6, clippedPct: 0, estSnrDb: 40);
    };
    for (final n in ['a', 'b', 'c']) {
      await home.add(tester, n, wav: silentWav());
    }
    await home.start(tester, size: const Size(1280, 800));
    // One wait for each: a waveform takes many small reads.
    Future<void> ready() async {
      for (var n = 1; n <= 3; n++) {
        await pumpUntil(
          tester,
          () => find.textContaining('SNR').evaluate().length >= n,
        );
      }
    }

    await ready();
    expect((most, decoded), (1, 3));
    // This refreshes the list.
    await tester.tap(find.text('a'));
    await home.settleIo(tester);
    await ready();
    expect((most, decoded), (1, 3));
    await home.finish(tester);
  });

  testWidgets('the search ignores accents, also decomposed ones', (
    tester,
  ) async {
    for (final n in ['Grabación 1', 'Sen\u0303al', 'c', 'd', 'e', 'f']) {
      await home.add(tester, n, file: '${n.length}$n.wav');
    }
    await home.start(tester);
    for (final (query, name) in [
      ('grabacion', 'Grabación 1'),
      ('senal', 'Sen\u0303al'),
      ('SEÑAL', 'Sen\u0303al'),
    ]) {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump();
      expect(find.byType(ListTile), findsOneWidget, reason: query);
      expect(home.tile(name), findsOneWidget, reason: query);
    }
    await home.finish(tester);
  });

  testWidgets('a new take is shown although a search was active', (
    tester,
  ) async {
    for (final n in ['Ana 1', 'b', 'c', 'd', 'e', 'f']) {
      await home.add(tester, n);
    }
    home.recorder.take = silentWav();
    await home.start(tester);
    await tester.enterText(find.byType(TextField), 'ana');
    await tester.pump();
    expect(find.byType(ListTile), findsOneWidget);
    await home.record(tester);
    await home.stop(tester);
    await home.waitFor(tester, 'Recording 2');
    expect(find.byType(ListTile), findsNWidgets(7));
    await home.finish(tester);
  });

  testWidgets('the search field is clear of a notch', (tester) async {
    for (final n in ['Ana 1', 'Ana 2', 'Bruno', 'Carla', 'Dario', 'Elena']) {
      await home.add(tester, n);
    }
    await home.start(
      tester,
      size: const Size(874, 402),
      padding: const EdgeInsets.only(left: 62, right: 62, bottom: 20),
    );
    final field = tester.getRect(find.byType(TextField));
    expect(field.left, greaterThanOrEqualTo(62));
    expect(field.right, lessThanOrEqualTo(874 - 62));
    await home.finish(tester);
  });
}
