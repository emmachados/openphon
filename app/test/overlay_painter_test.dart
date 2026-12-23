import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/view_prefs.dart';
import 'package:openphon/src/ui/analysis/overlay_painter.dart';

import 'analysis_harness.dart';

// Plot of 400 x 200 px at (44, 0). Default viewport 0..1 s: x = 44 + 400 t.
// F0 in 100..500 Hz: y = 200 - (f - 100) / 400 * 200. Intensity:
// y = 200 - dB * 2. Formants up to 5000 Hz: y = 200 - f / 25.
const _size = Size(444, 220);
const _plot = Rect.fromLTWH(44, 0, 400, 200);

double _x(double t) => 44 + 400 * t;
double _pitchY(double hz) => 200 - (hz - 100) / 400 * 200;

TestController _controller({double durationS = 1}) {
  final c = TestController()
    ..durationS = durationS
    ..viewport = TimeViewport(0, durationS);
  c.settings = c.settings.copyWith(pitchFloorHz: 100, pitchCeilingHz: 500);
  return c;
}

Future<List<Invocation>> _paint(
  WidgetTester tester,
  AnalysisController c, {
  ViewPrefs prefs = const ViewPrefs(),
}) async {
  await tester.pumpWidget(
    localizedApp(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: _size,
          child: TrackOverlay(controller: c, viewPrefs: prefs),
        ),
      ),
    ),
  );
  return recordPaint(painterUnder(tester, find.byType(TrackOverlay)), _size);
}

List<ui.Path> _paths(List<Invocation> calls, Color color) => [
  for (final c in callsNamed(calls, #drawPath))
    if ((c.positionalArguments[1] as Paint).color.toARGB32() ==
        color.toARGB32())
      c.positionalArguments[0] as ui.Path,
];

/// Start, end and length of a path with one contour.
({Offset start, Offset end, double length}) _trace(ui.Path path) {
  final metrics = path.computeMetrics().toList();
  expect(metrics, hasLength(1));
  final m = metrics.single;
  return (
    start: m.getTangentForOffset(0)!.position,
    end: m.getTangentForOffset(m.length)!.position,
    length: m.length,
  );
}

List<({Offset center, double radius, Paint paint})> _circles(
  List<Invocation> calls,
) => [
  for (final c in callsNamed(calls, #drawCircle))
    (
      center: c.positionalArguments[0] as Offset,
      radius: c.positionalArguments[1] as double,
      paint: c.positionalArguments[2] as Paint,
    ),
];

void main() {
  const pitchColor = Color(ViewPrefs.defaultPitchColor);
  const intensityColor = Color(ViewPrefs.defaultIntensityColor);

  testWidgets('without tracks only the pitch axis is painted', (tester) async {
    final calls = await _paint(tester, _controller());
    expect(calls.map((c) => c.memberName), [
      #save,
      #clipRect,
      #restore,
      #drawParagraph,
      #drawParagraph,
    ]);
    expect(calls[1].positionalArguments.first, _plot);
  });

  testWidgets('F0 is placed on the plot and breaks at unvoiced frames', (
    tester,
  ) async {
    final c = _controller()
      ..f0Track = f0Data([0.1, 0.2, 0.3, 0.4, 0.5], [200, 300, 0, 300, 200]);
    final calls = await _paint(tester, c);
    final paths = _paths(calls, pitchColor);
    expect(paths, hasLength(2));
    final a = _trace(paths[0]);
    expect(a.start, offsetCloseTo(Offset(_x(0.1), _pitchY(200))));
    expect(a.end, offsetCloseTo(Offset(_x(0.2), _pitchY(300))));
    final b = _trace(paths[1]);
    expect(b.start, offsetCloseTo(Offset(_x(0.4), _pitchY(300))));
    expect(b.end, offsetCloseTo(Offset(_x(0.5), _pitchY(200))));
    final paint =
        callsNamed(calls, #drawPath).first.positionalArguments[1] as Paint;
    expect(paint.strokeWidth, 2.5);
    expect(paint.style, PaintingStyle.stroke);
  });

  testWidgets('F0 out of range is at the edges', (tester) async {
    final c = _controller()
      ..f0Track = f0Data([0.25, 0.5, 0.75], [700, 300, 60]);
    final paths = _paths(await _paint(tester, c), pitchColor);
    final trace = _trace(paths.single);
    expect(trace.start, offsetCloseTo(const Offset(144, 0)));
    expect(trace.end, offsetCloseTo(const Offset(344, 200)));
    // Through (244, 100): two legs of sqrt(100^2 + 100^2).
    expect(trace.length, closeTo(2 * 141.4213562, 1e-3));
  });

  testWidgets('frames beyond the margin are left out', (tester) async {
    final c = _controller()..viewport = const TimeViewport(0.4, 0.6);
    // x = 44 + (t - 0.4) * 2000. Frames up to 50 ms outside are kept, to
    // reach the edges of the plot.
    c.f0Track = f0Data([0.3, 0.36, 0.5, 0.64, 0.7], [300, 300, 300, 300, 300]);
    final calls = await _paint(tester, c);
    final bounds = _paths(calls, pitchColor).single.getBounds();
    expect(bounds.left, closeTo(-36, 1e-6));
    expect(bounds.right, closeTo(524, 1e-6));
    expect(calls[1].positionalArguments.first, _plot);
    final restoreAt = calls.indexWhere((c) => c.memberName == #restore);
    final pathAt = calls.indexWhere((c) => c.memberName == #drawPath);
    expect(pathAt, lessThan(restoreAt));
  });

  testWidgets('intensity breaks at silent and non-finite frames', (
    tester,
  ) async {
    final c = _controller()
      ..intensityTrack = intensityData(
        [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7],
        [50, 80, -300, 120, double.nan, -10, 25],
      );
    final paths = _paths(await _paint(tester, c), intensityColor);
    expect(paths, hasLength(3));
    final a = _trace(paths[0]);
    expect(a.start, offsetCloseTo(Offset(_x(0.1), 100)));
    expect(a.end, offsetCloseTo(Offset(_x(0.2), 40)));
    // A lone frame above 100 dB, at the top.
    expect(paths[1].getBounds(), rectCloseTo(Rect.fromLTWH(_x(0.4), 0, 0, 0)));
    final c3 = _trace(paths[2]);
    expect(c3.start, offsetCloseTo(Offset(_x(0.6), 200)));
    expect(c3.end, offsetCloseTo(Offset(_x(0.7), 150)));
  });

  testWidgets('formants paint one dot per visible value', (tester) async {
    final c = _controller()..viewport = const TimeViewport(0, 0.5);
    // 0..0.5 s: x = 44 + 800 t.
    c.formantTrack = formantData(
      [0.25, 0.5, 0.75],
      [
        [500, 0, 2500, 6000],
        [1000, 2000, 3000, 5000],
        [700, 1200, 2600, 3500],
      ],
    );
    final dots = _circles(await _paint(tester, c));
    expect(dots.map((d) => d.center), [
      offsetCloseTo(const Offset(244, 180)),
      offsetCloseTo(const Offset(244, 100)),
      offsetCloseTo(const Offset(444, 160)),
      offsetCloseTo(const Offset(444, 120)),
      offsetCloseTo(const Offset(444, 80)),
      offsetCloseTo(const Offset(444, 0)),
    ]);
    expect(dots.map((d) => d.radius), everyElement(1.6));
  });

  testWidgets('each formant keeps its color; a chosen color serves all', (
    tester,
  ) async {
    final c = _controller();
    c.formantTrack = formantData(
      [0.25, 0.5],
      [
        [500, 0, 2500],
        [600, 1500, 2600],
      ],
    );
    final palette = const ViewPrefs().formants;
    List<int> argb(List<Color> colors) => [
      for (final c in colors) c.toARGB32(),
    ];
    Future<List<int>> drawn(ViewPrefs view) async => argb([
      for (final d in _circles(await _paint(tester, c, prefs: view)))
        d.paint.color,
    ]);
    // F3 keeps its color without F2.
    expect(
      await drawn(const ViewPrefs()),
      argb([palette[0], palette[2], palette[0], palette[1], palette[2]]),
    );
    expect(
      await drawn(const ViewPrefs(formantColor: 0xFF009E73)),
      List.filled(5, 0xFF009E73),
    );
  });

  testWidgets('no formants 30 dB below the loudest frame', (tester) async {
    final c = _controller();
    c.formantTrack = formantData(
      [0.25, 0.5, 0.75],
      [
        [500],
        [1000],
        [700],
      ],
    );
    c.intensityTrack = intensityData([0.25, 0.5, 0.75], [70, 40, 39.9]);
    expect(_circles(await _paint(tester, c)).map((d) => d.center.dx), [
      closeTo(_x(0.25), 1e-6),
      closeTo(_x(0.5), 1e-6),
    ]);
    expect(c.formantsAt(0.75), [700]);
  });

  testWidgets('hidden layers paint nothing while their tracks exist', (
    tester,
  ) async {
    final c = _controller()
      ..f0Track = f0Data([0.1, 0.2], [200, 200])
      ..intensityTrack = intensityData([0.1, 0.2], [60, 60])
      ..formantTrack = formantData(
        [0.1],
        [
          [500, 1500, 2500],
        ],
      );
    final calls = await _paint(
      tester,
      c,
      prefs: const ViewPrefs(
        showPitch: false,
        showFormants: false,
        showIntensity: false,
      ),
    );
    expect(calls.map((c) => c.memberName), [#save, #clipRect, #restore]);
  });

  testWidgets('track colors and mark scale come from the view preferences', (
    tester,
  ) async {
    final c = _controller()
      ..f0Track = f0Data([0.1, 0.2], [200, 200])
      ..intensityTrack = intensityData([0.1, 0.2], [60, 60])
      ..formantTrack = formantData(
        [0.1],
        [
          [500],
        ],
      );
    final prefs = const ViewPrefs().withHighVisibilityPreset();
    final calls = await _paint(tester, c, prefs: prefs);
    final paints = {
      for (final call in callsNamed(calls, #drawPath))
        (call.positionalArguments[1] as Paint).color.toARGB32():
            (call.positionalArguments[1] as Paint).strokeWidth,
    };
    expect(paints, {
      ViewPrefs.okabeBlue: 2.5 * 1.5,
      ViewPrefs.okabeOrange: 1.5 * 1.5,
    });
    final dot = _circles(calls).single;
    expect(dot.radius, closeTo(1.6 * 1.5, 1e-9));
    expect(dot.paint.color, sameColor(const Color(ViewPrefs.okabeVermillion)));
  });

  group('pitch edit mode', () {
    TestController editing({double durationS = 1}) {
      final c = _controller(durationS: durationS)..pitchEditMode = true;
      c.f0Candidates = candidates(
        times: [0.1, 0.11, 0.12],
        f0: [200, 300, 0],
        perFrame: [
          [200, 400],
          [300],
          [],
        ],
      );
      return c;
    }

    testWidgets('rings when frames are 3 px apart', (tester) async {
      // Frames of 10 ms at 400 px per second: 4 px apart.
      final rings = _circles(await _paint(tester, editing()));
      expect(rings.map((r) => r.center), [
        offsetCloseTo(Offset(_x(0.1), _pitchY(200))),
        offsetCloseTo(Offset(_x(0.1), _pitchY(400))),
        offsetCloseTo(Offset(_x(0.11), _pitchY(300))),
      ]);
      for (final r in rings) {
        expect(r.radius, 3);
        expect(r.paint.style, PaintingStyle.stroke);
        expect(r.paint.color, sameColor(pitchColor.withValues(alpha: 0.55)));
      }
    });

    testWidgets('hides the rings when frames are closer than 3 px', (
      tester,
    ) async {
      // 2 s in 400 px: 2 px apart.
      final c = editing(durationS: 2);
      expect(_circles(await _paint(tester, c)), isEmpty);
    });

    testWidgets('no rings outside edit mode', (tester) async {
      final c = editing()..pitchEditMode = false;
      expect(_circles(await _paint(tester, c)), isEmpty);
    });

    // The curve is drawn too, the axis labels are not.
    testWidgets('rings stay visible with the pitch layer hidden', (
      tester,
    ) async {
      final calls = await _paint(
        tester,
        editing(),
        prefs: const ViewPrefs(showPitch: false),
      );
      expect(_circles(calls), hasLength(3));
      expect(callsNamed(calls, #drawParagraph), isEmpty);
    });
  });

  testWidgets('edited frames get a square or a cross', (tester) async {
    final c = _controller()
      ..f0Track = f0Data([0.1, 0.2, 0.3], [200, 300, 0])
      ..f0EditedMask = [false, true, true];
    final calls = await _paint(tester, c);
    final square = callsNamed(calls, #drawRect).single;
    expect(
      square.positionalArguments[0],
      rectCloseTo(
        Rect.fromCenter(center: Offset(_x(0.2), 100), width: 5, height: 5),
      ),
    );
    // Cross of half-size 2.5 centered 1 px above the floor: y = 196.5.
    final x = _x(0.3);
    final lines = [
      for (final l in callsNamed(calls, #drawLine))
        (
          l.positionalArguments[0] as Offset,
          l.positionalArguments[1] as Offset,
        ),
    ];
    expect(lines, hasLength(2));
    expect(lines[0].$1, offsetCloseTo(Offset(x - 2.5, 194)));
    expect(lines[0].$2, offsetCloseTo(Offset(x + 2.5, 199)));
    expect(lines[1].$1, offsetCloseTo(Offset(x - 2.5, 199)));
    expect(lines[1].$2, offsetCloseTo(Offset(x + 2.5, 194)));
  });

  testWidgets('pitch axis labels at the floor and ceiling', (tester) async {
    final calls = await _paint(tester, _controller());
    final labels = [
      for (final p in callsNamed(calls, #drawParagraph))
        (
          p.positionalArguments[0] as ui.Paragraph,
          p.positionalArguments[1] as Offset,
        ),
    ];
    expect(labels, hasLength(2));
    final (floorText, floorAt) = labels[0];
    final (ceilText, ceilAt) = labels[1];
    // Floor at the bottom and ceiling at the top, both inside the plot.
    expect(floorAt.dy + floorText.height, closeTo(200, 1e-6));
    expect(ceilAt.dy, 0);
    for (final (text, at) in labels) {
      expect(at.dx + text.maxIntrinsicWidth, closeTo(_plot.right - 2, 1));
    }
  });

  testWidgets('repaints only when what it draws changes', (tester) async {
    final c = _controller();
    await _paint(tester, c);
    final first = painterUnder(tester, find.byType(TrackOverlay));
    c.notifyListeners();
    await tester.pump();
    final same = painterUnder(tester, find.byType(TrackOverlay));
    expect(same.shouldRepaint(first), isFalse);
    c.setViewport(0.2, 0.6);
    await tester.pump(const Duration(milliseconds: 150));
    final moved = painterUnder(tester, find.byType(TrackOverlay));
    expect(moved.shouldRepaint(same), isTrue);
  });
}
