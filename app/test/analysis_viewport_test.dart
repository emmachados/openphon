import 'dart:math' as math;
import 'dart:ui' show SemanticsAction;

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Interval;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/readout_panel.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart'
    show kFreqAxisWidth;
import 'package:openphon/src/ui/analysis/tier_view.dart';
import 'package:openphon/src/ui/analysis/waveform_view.dart';

import 'analysis_harness.dart';

const _doubleTapWindow = Duration(milliseconds: 400);

Future<void> _tapAt(
  WidgetTester tester,
  Offset at, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  await tester.tapAt(at, kind: kind);
  await tester.pump(_doubleTapWindow);
}

/// Drags in moves of [step] px, like a real pointer.
Future<void> _drag(
  WidgetTester tester,
  Offset from,
  Offset to, {
  required PointerDeviceKind kind,
  double step = 1,
}) async {
  final gesture = await tester.startGesture(from, kind: kind);
  final delta = to - from;
  final n = (delta.distance / step).ceil();
  for (var i = 0; i < n; i++) {
    await gesture.moveBy(delta / n.toDouble());
  }
  await gesture.up();
  await tester.pump(_doubleTapWindow);
}

List<int> _boundariesMs(TestController c) => [
  for (final iv
      in (c.annotation!.doc.tiers.first as IntervalTierModel).intervals.skip(1))
    (iv.xmin * 1000).round(),
];

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  group('tap', () {
    testWidgets('on the spectrogram sets time and frequency', (tester) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      final g = ViewportGeometry.of(tester);
      // Halfway up a plot of 0..5000 Hz.
      await _tapAt(tester, g.at(0.25, c.viewport, frac: 0.5));
      expect(c.cursorTimeS, closeTo(0.25, 1e-9));
      expect(c.cursorFreqHz, closeTo(2500, 1e-6));
      expect(c.fakePlayback.seeks.last, const Duration(milliseconds: 250));
      expect(find.text('Cursor 0.250 s, 2500 Hz'), findsOneWidget);
    });

    testWidgets('on the waveform or the time axis sets no frequency', (
      tester,
    ) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      final g = ViewportGeometry.of(tester);
      await _tapAt(tester, Offset(g.x(0.75, c.viewport), g.area.top + 50));
      expect(c.cursorTimeS, closeTo(0.75, 1e-9));
      expect(c.cursorFreqHz, isNull);
      expect(find.textContaining(' s, '), findsNothing);
      await _tapAt(tester, Offset(g.x(0.5, c.viewport), g.area.bottom - 5));
      expect(c.cursorTimeS, closeTo(0.5, 1e-9));
      expect(c.cursorFreqHz, isNull);
    });

    testWidgets('left of the plot clamps the cursor to the start', (
      tester,
    ) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      final g = ViewportGeometry.of(tester);
      await _tapAt(tester, Offset(g.area.left + 10, g.y(0.5)));
      expect(c.cursorTimeS, 0);
    });

    testWidgets('maps through a zoomed viewport', (tester) async {
      final c = TestController(openDurationS: 4);
      await pumpAnalysisView(tester, c, db: db);
      c.setViewport(1, 2);
      await tester.pump(const Duration(milliseconds: 150));
      final g = ViewportGeometry.of(tester);
      await _tapAt(tester, g.at(1.6, c.viewport));
      expect(c.cursorTimeS, closeTo(1.6, 1e-9));
    });

    testWidgets('moves the playback cursor line to the tapped time', (
      tester,
    ) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      final g = ViewportGeometry.of(tester);
      await _tapAt(tester, g.at(0.25, c.viewport));
      final line = callsNamed(
        recordPaint(painterNamed(tester, '_CursorPainter'), g.area.size),
        #drawLine,
      ).single;
      final x = kFreqAxisWidth + 0.25 * g.plotWidth;
      expect(line.positionalArguments[0], offsetCloseTo(Offset(x, 0)));
      expect(
        line.positionalArguments[1],
        offsetCloseTo(Offset(x, g.area.height - 20)),
      );
      // Out of view: nothing drawn.
      c.setViewport(0.5, 1);
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        recordPaint(painterNamed(tester, '_CursorPainter'), g.area.size),
        isEmpty,
      );
    });
  });

  testWidgets('double tap zooms to fit', (tester) async {
    final c = TestController(openDurationS: 2);
    await pumpAnalysisView(tester, c, db: db);
    c.setViewport(0.5, 1);
    await tester.pump(const Duration(milliseconds: 150));
    final g = ViewportGeometry.of(tester);
    final at = g.at(0.7, c.viewport);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 150));
    expect(c.viewport, const TimeViewport(0, 2));
  });

  group('selection', () {
    testWidgets('a mouse drag selects from the press to the release', (
      tester,
    ) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      final g = ViewportGeometry.of(tester);
      await _drag(
        tester,
        g.at(0.2, c.viewport),
        g.at(0.6, c.viewport),
        kind: PointerDeviceKind.mouse,
      );
      // The mouse pan slop is 2 px.
      expect(c.selection!.t0, closeTo(0.2, g.seconds(3, c.viewport)));
      expect(c.selection!.t1, closeTo(0.6, 1e-9));
      expect(
        find.text('Selection ${c.selection!.span.toStringAsFixed(3)} s'),
        findsOneWidget,
      );
    });

    testWidgets('a drag from a selection edge moves only that edge', (
      tester,
    ) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.25, 0.5));
      await tester.pump();
      final g = ViewportGeometry.of(tester);
      await _drag(
        tester,
        g.at(0.5, c.viewport),
        g.at(0.7, c.viewport),
        kind: PointerDeviceKind.mouse,
      );
      expect(c.selection!.t0, 0.25);
      expect(c.selection!.t1, closeTo(0.7, 1e-9));
      await _drag(
        tester,
        g.at(0.25, c.viewport),
        g.at(0.1, c.viewport),
        kind: PointerDeviceKind.mouse,
      );
      expect(c.selection!.t0, closeTo(0.1, 1e-9));
      expect(c.selection!.t1, closeTo(0.7, 1e-9));
    });

    testWidgets('dragging an edge past the other edge flips the selection', (
      tester,
    ) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.4, 0.5));
      await tester.pump();
      final g = ViewportGeometry.of(tester);
      await _drag(
        tester,
        g.at(0.5, c.viewport),
        g.at(0.3, c.viewport),
        kind: PointerDeviceKind.mouse,
      );
      expect(c.selection!.t0, closeTo(0.3, 1e-9));
      expect(c.selection!.t1, 0.4);
    });

    testWidgets('the wash and edge handles span the selection', (tester) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.25, 0.5));
      await tester.pump();
      final g = ViewportGeometry.of(tester);
      final calls = recordPaint(
        painterNamed(tester, '_SelectionPainter'),
        g.area.size,
      );
      final left = kFreqAxisWidth + 0.25 * g.plotWidth;
      final right = kFreqAxisWidth + 0.5 * g.plotWidth;
      final bottom = g.area.height - 20;
      expect(
        callsNamed(calls, #drawRect).single.positionalArguments[0],
        rectCloseTo(Rect.fromLTRB(left, 0, right, bottom)),
      );
      expect(
        [
          for (final l in callsNamed(calls, #drawLine))
            (l.positionalArguments[0] as Offset).dx,
        ],
        [closeTo(left, 1e-6), closeTo(right, 1e-6)],
      );
      final pills = [
        for (final r in callsNamed(calls, #drawRRect))
          (r.positionalArguments[0] as RRect).outerRect,
      ];
      expect(pills, [
        rectCloseTo(
          Rect.fromCenter(
            center: Offset(left, bottom / 2),
            width: 6,
            height: 28,
          ),
        ),
        rectCloseTo(
          Rect.fromCenter(
            center: Offset(right, bottom / 2),
            width: 6,
            height: 28,
          ),
        ),
      ]);
    });

    testWidgets('the selection is clipped to the plot', (tester) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      c.setViewport(0.4, 0.6);
      c.setSelection(const TimeSelection(0.25, 0.5));
      await tester.pump(const Duration(milliseconds: 150));
      final g = ViewportGeometry.of(tester);
      var calls = recordPaint(
        painterNamed(tester, '_SelectionPainter'),
        g.area.size,
      );
      expect(
        callsNamed(calls, #drawRect).single.positionalArguments[0],
        rectCloseTo(
          Rect.fromLTRB(
            kFreqAxisWidth,
            0,
            kFreqAxisWidth + 0.5 * g.plotWidth,
            g.area.height - 20,
          ),
        ),
      );
      c.setSelection(const TimeSelection(0.1, 0.3));
      await tester.pump();
      calls = recordPaint(
        painterNamed(tester, '_SelectionPainter'),
        g.area.size,
      );
      expect(calls, isEmpty);
    });
  });

  testWidgets('a finger pressed on a selection edge drags that edge', (
    tester,
  ) async {
    final c = TestController();
    await pumpAnalysisView(tester, c, db: db);
    c.setSelection(const TimeSelection(0.25, 0.5));
    await tester.pump();
    final g = ViewportGeometry.of(tester);
    await _drag(
      tester,
      g.at(0.5, c.viewport),
      g.at(0.7, c.viewport),
      kind: PointerDeviceKind.touch,
      step: 2,
    );
    expect(c.selection!.t0, 0.25);
    expect(c.selection!.t1, closeTo(0.7, 1e-9));
  });

  group('touch selection anchoring', () {
    testWidgets('a finger drag selection starts where the finger went down', (
      tester,
    ) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      final g = ViewportGeometry.of(tester);
      await _drag(
        tester,
        g.at(0.2, c.viewport),
        g.at(0.6, c.viewport),
        kind: PointerDeviceKind.touch,
        step: 2,
      );
      expect(c.selection!.t0, closeTo(0.2, g.seconds(2, c.viewport)));
    });

    testWidgets('a finger within 24 px drags an edge', (tester) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.25, 0.5));
      await tester.pump();
      final g = ViewportGeometry.of(tester);
      await _drag(
        tester,
        g.at(0.5, c.viewport) + const Offset(10, 0),
        g.at(0.7, c.viewport),
        kind: PointerDeviceKind.touch,
        step: 2,
      );
      expect(c.selection!.t0, 0.25);
    });
  });

  testWidgets('a pinch keeps its midpoint in place', (tester) async {
    final c = TestController(openDurationS: 2);
    await pumpAnalysisView(tester, c, db: db);
    final g = ViewportGeometry.of(tester);
    final mid = g.at(1.0, c.viewport);
    final a = await tester.startGesture(
      mid - const Offset(50, 0),
      kind: PointerDeviceKind.touch,
      pointer: 1,
    );
    final b = await tester.startGesture(
      mid + const Offset(50, 0),
      kind: PointerDeviceKind.touch,
      pointer: 2,
    );
    Future<void> spread(int px) async {
      for (var i = 0; i < px; i++) {
        await a.moveBy(const Offset(-1, 0));
        await b.moveBy(const Offset(1, 0));
      }
      await tester.pump();
    }

    // 100 to 160 px apart is past the scale slop.
    await spread(30);
    final at160 = c.viewport;
    expect(at160.span, lessThan(2));
    // 160 to 200 px: the span shrinks by 160 / 200.
    await spread(20);
    expect(c.viewport.span, closeTo(at160.span * 160 / 200, 1e-9));
    // The fingers move one at a time: the focal point can be half a pixel off.
    final onePx = g.seconds(1, const TimeViewport(0, 2));
    for (final vp in [at160, c.viewport]) {
      expect(vp.t0 + vp.span / 2, closeTo(1.0, onePx));
    }
    await a.up();
    await b.up();
    await tester.pump(const Duration(milliseconds: 150));
    expect(c.selection, isNull);
  });

  testWidgets('the mouse wheel zooms about the pointer and Shift+wheel pans', (
    tester,
  ) async {
    final c = TestController(openDurationS: 2);
    await pumpAnalysisView(tester, c, db: db);
    final g = ViewportGeometry.of(tester);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(g.at(0.5, c.viewport)));
    // Zoom factor exp(dy * 0.0015) = 0.5 about t = 0.5 s.
    await tester.sendEventToBinding(
      pointer.scroll(Offset(0, math.log(0.5) / 0.0015)),
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(c.viewport.t0, closeTo(0.25, 1e-9));
    expect(c.viewport.t1, closeTo(1.25, 1e-9));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    // A fifth of the plot width of wheel travel pans a fifth of the span.
    await tester.sendEventToBinding(
      pointer.scroll(Offset(0, ViewportGeometry.of(tester).plotWidth / 5)),
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump(const Duration(milliseconds: 150));
    expect(c.viewport.t0, closeTo(0.45, 1e-9));
    expect(c.viewport.t1, closeTo(1.45, 1e-9));
  });

  group('pitch edit mode', () {
    // Eleven frames of 100 ms. Frame 5 (0.5 s) is at 200 Hz, with a second
    // candidate at 400 Hz. Pitch range 75..600 Hz.
    TestController editing() {
      final c = TestController(
        trackLoader: FakeTrackLoader(
          f0: candidates(
            times: frameTimes(11, step: 0.1),
            f0: List.filled(11, 200),
            perFrame: List.generate(11, (_) => [200.0, 400.0]),
          ),
        ),
      );
      return c;
    }

    double frac(double hz) => (hz - 75) / (600 - 75);

    testWidgets('a tap on a ring chooses the candidate', (tester) async {
      final c = editing();
      await pumpAnalysisView(tester, c, db: db);
      c.togglePitchEditMode();
      await tester.pump();
      final g = ViewportGeometry.of(tester);
      // 6 px off the ring; the mouse reach is 12 px.
      await _tapAt(
        tester,
        g.at(0.5, c.viewport, frac: frac(400)) + const Offset(0, 6),
      );
      expect(c.f0Track!.f0Hz[5], 400);
      expect(c.cursorTimeS, isNull);
    });

    testWidgets('a tap away from every candidate moves the cursor instead', (
      tester,
    ) async {
      final c = editing();
      await pumpAnalysisView(tester, c, db: db);
      c.togglePitchEditMode();
      await tester.pump();
      final g = ViewportGeometry.of(tester);
      await _tapAt(tester, g.at(0.5, c.viewport, frac: frac(300)));
      expect(c.f0Track!.f0Hz[5], 200);
      expect(c.cursorTimeS, closeTo(0.5, 1e-9));
    });
  });

  group('keyboard', () {
    Future<TestController> annotated(
      WidgetTester tester, {
      List<String>? saves,
    }) async {
      final c = TestController(
        writeAnnotation: ({required path, required data}) async =>
            saves?.add(path),
      );
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      await tester.pump();
      return c;
    }

    Future<void> chord(
      WidgetTester tester,
      List<LogicalKeyboardKey> keys,
    ) async {
      for (final k in keys) {
        await tester.sendKeyDownEvent(k);
      }
      for (final k in keys.reversed) {
        await tester.sendKeyUpEvent(k);
      }
      await tester.pump();
    }

    testWidgets('Enter inserts a boundary and Delete removes it', (
      tester,
    ) async {
      final c = await annotated(tester);
      c.setCursor(0.3);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(_boundariesMs(c), [300]);
      c.setCursor(0.6);
      await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
      await tester.pump();
      expect(_boundariesMs(c), [300, 600]);
      c.annotationTap(0, 0.6, tolS: 0.01);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(_boundariesMs(c), [300]);
      c.annotationTap(0, 0.3, tolS: 0.01);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(_boundariesMs(c), isEmpty);
    });

    testWidgets('Ctrl+Z undoes, Ctrl+Shift+Z and Ctrl+Y redo annotation '
        'edits', (tester) async {
      final c = await annotated(tester);
      c.setCursor(0.3);
      c.annotationInsertAtCursor();
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
      ]);
      expect(_boundariesMs(c), isEmpty);
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.keyZ,
      ]);
      expect(_boundariesMs(c), [300]);
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
      ]);
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyY,
      ]);
      expect(_boundariesMs(c), [300]);
    });

    testWidgets('undo and redo in pitch edit mode', (tester) async {
      final c = TestController(
        trackLoader: FakeTrackLoader(
          f0: candidates(
            times: frameTimes(5, step: 0.1),
            f0: List.filled(5, 200),
          ),
        ),
      );
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      c.setCursor(0.3);
      c.annotationInsertAtCursor();
      c.togglePitchEditMode();
      c.setSelection(const TimeSelection(0.05, 0.25));
      c.pitchUnvoice();
      await tester.pump();
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
      ]);
      expect(c.f0Track!.f0Hz.toList(), [200, 200, 200, 200, 200]);
      expect(_boundariesMs(c), [300]);
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyY,
      ]);
      expect(c.f0Track!.f0Hz.toList(), [200, 0, 0, 200, 200]);
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyZ,
      ]);
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.keyZ,
      ]);
      expect(c.f0Track!.f0Hz.toList(), [200, 0, 0, 200, 200]);
    });

    testWidgets('Ctrl+S saves the TextGrid beside the recording', (
      tester,
    ) async {
      final saves = <String>[];
      final c = await annotated(tester, saves: saves);
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.keyS,
      ]);
      await tester.pump();
      expect(saves, ['session.TextGrid']);
      expect(c.annotation!.dirty, isFalse);
      expect(find.text('TextGrid saved'), findsOneWidget);
    });
  });

  // The labels of the viewport share one node; the overlays add none.
  testWidgets('the viewport, readout and tiers are exposed to assistive '
      'technology', (tester) async {
    final handle = tester.ensureSemantics();
    final c = TestController();
    await pumpAnalysisView(tester, c, db: db);
    final viewport = tester.getSemantics(find.byType(WaveformView));
    expect(viewport.label.split('\n'), [
      'Waveform',
      'Spectrogram. Tap to read values at a point.',
    ]);
    expect(viewport.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(
      tester.getSemantics(find.byType(ReadoutPanel)).label,
      contains('Tap the spectrogram to read values'),
    );
    final g = ViewportGeometry.of(tester);
    await _tapAt(tester, g.at(0.25, c.viewport));
    expect(
      tester.getSemantics(find.byType(ReadoutPanel)).label,
      contains('Cursor 0.250 s'),
    );
    c.newAnnotation();
    await tester.pump();
    expect(
      tester.getSemantics(find.byType(TierView)).label,
      startsWith('Annotation tiers: phones. Active tier: phones.'),
    );
    handle.dispose();
  });

  testWidgets('the workbench keeps the frame of an unvoiced, empty analysis', (
    tester,
  ) async {
    final c = TestController(
      trackLoader: FakeTrackLoader(
        f0: candidates(times: frameTimes(3), f0: [0, 0, 0]),
        intensityTrack: intensityData(frameTimes(3), [-300, -300, -300]),
        formantTrack: formantData(frameTimes(3), [
          [0, 0, 0],
          [0, 0, 0],
          [0, 0, 0],
        ]),
      ),
    );
    await pumpAnalysisView(tester, c, db: db);
    final g = ViewportGeometry.of(tester);
    await _tapAt(tester, g.at(0.01, c.viewport));
    expect(find.text('F0 unvoiced'), findsOneWidget);
    expect(find.text('Intensity —'), findsOneWidget);
    expect(find.text('F1 —'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
