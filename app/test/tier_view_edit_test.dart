import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart' hide Interval;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/annotation/annotation_editor.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/ui/analysis/tier_view.dart';

import 'analysis_harness.dart';

// Plot of 400 px for 1 s: x = 44 + 400 t. Tier 0 (intervals) is at y 0..36,
// tier 1 (points) at y 36..72.
TestController _controller() {
  final c = TestController()
    ..durationS = 1
    ..viewport = const TimeViewport(0, 1);
  c.annotation = AnnotationEditor(
    const AnnotationDoc(
      xmin: 0,
      xmax: 1,
      tiers: [
        IntervalTierModel(
          name: 'seg',
          intervals: [Interval(0, 0.5, 'a'), Interval(0.5, 1, 'b')],
        ),
        PointTierModel(
          name: 'pts',
          points: [AnnotationPoint(0.25, 'H'), AnnotationPoint(0.75, 'L')],
        ),
      ],
    ),
  );
  return c;
}

Future<Offset> _pump(WidgetTester tester, TestController c) async {
  await tester.pumpWidget(
    localizedApp(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: 444, child: TierView(controller: c)),
      ),
    ),
  );
  return tester.getTopLeft(find.byType(TierView));
}

Future<void> _doubleTap(WidgetTester tester, Offset at) async {
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

List<String> _labels(TestController c) => [
  for (final iv in (c.annotation!.doc.tiers[0] as IntervalTierModel).intervals)
    iv.text,
];

List<String> _marks(TestController c) => [
  for (final p in (c.annotation!.doc.tiers[1] as PointTierModel).points) p.mark,
];

void main() {
  testWidgets('double-tap edits an interval in one undo step', (tester) async {
    final c = _controller();
    final origin = await _pump(tester, c);
    await _doubleTap(tester, origin + const Offset(344, 18));
    final field = find.byType(TextField);
    expect(field, findsOneWidget);
    expect(
      tester.getRect(field),
      rectCloseTo(const Rect.fromLTRB(244, 0, 444, 36).shift(origin)),
    );
    expect(tester.widget<TextField>(field).controller!.text, 'b');
    await tester.enterText(field, 'bb');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(_labels(c), ['a', 'bb']);
    expect(c.annotationUndo(), isTrue);
    expect(_labels(c), ['a', 'b']);
  });

  testWidgets('Escape abandons the label edit', (tester) async {
    final c = _controller();
    final origin = await _pump(tester, c);
    await _doubleTap(tester, origin + const Offset(100, 18));
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(_labels(c), ['a', 'b']);
  });

  testWidgets('a tap elsewhere on the strip commits the edit', (tester) async {
    final c = _controller();
    final origin = await _pump(tester, c);
    await _doubleTap(tester, origin + const Offset(100, 18));
    await tester.enterText(find.byType(TextField), 'x');
    await tester.tapAt(origin + const Offset(344, 18));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(TextField), findsNothing);
    expect(_labels(c), ['x', 'b']);
  });

  testWidgets('double-tap near a point edits its mark', (tester) async {
    final c = _controller();
    final origin = await _pump(tester, c);
    // H at 0.25 s is at x = 144; 10 px off is within twice the slop of 8 px.
    await _doubleTap(tester, origin + const Offset(154, 54));
    final field = find.byType(TextField);
    expect(
      tester.getRect(field),
      rectCloseTo(const Rect.fromLTRB(84, 36, 204, 72).shift(origin)),
    );
    expect(tester.widget<TextField>(field).controller!.text, 'H');
    await tester.enterText(field, 'H*');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(_marks(c), ['H*', 'L']);
  });

  testWidgets('double-tap away from any point does nothing', (tester) async {
    final c = _controller();
    final origin = await _pump(tester, c);
    // 0.5 s is 100 px from both points.
    await _doubleTap(tester, origin + const Offset(244, 54));
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('the editor closes when undo removes the edited point', (
    tester,
  ) async {
    final c = _controller();
    final origin = await _pump(tester, c);
    c.activeTier = 1;
    c.setCursor(0.9);
    expect(c.annotationInsertAtCursor(), isTrue);
    await tester.pump();
    // The third point, at 0.9 s: x = 404.
    await _doubleTap(tester, origin + const Offset(404, 54));
    expect(find.byType(TextField), findsOneWidget);
    c.annotationUndo();
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(_marks(c), ['H', 'L']);
  });

  testWidgets('a point can be dragged to a new time', (tester) async {
    final c = _controller();
    final origin = await _pump(tester, c);
    final gesture = await tester.startGesture(
      origin + const Offset(144, 54),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(c.annotationDrag!.isPoint, isTrue);
    expect(c.annotationDrag!.timeS, closeTo(0.35, 1e-9));
    await gesture.up();
    await tester.pump();
    final p = (c.annotation!.doc.tiers[1] as PointTierModel).points.first;
    expect(p.time, closeTo(0.35, 1e-9));
  });

  testWidgets('a tap near a point selects it', (tester) async {
    final c = _controller();
    final origin = await _pump(tester, c);
    // L at 0.75 s is at x = 344; 5 px off is within 8 px.
    await tester.tapAt(
      origin + const Offset(349, 54),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.activeTier, 1);
    expect(c.annotationHit!.isPoint, isTrue);
    expect(c.annotationHit!.index, 1);
    expect(c.cursorTimeS, 0.75);
  });

  group('painting', () {
    List<Invocation> paint(WidgetTester tester) =>
        recordPaint(painterNamed(tester, '_TierPainter'), const Size(444, 72));

    testWidgets('the selected point is emphasized', (tester) async {
      final c = _controller();
      await _pump(tester, c);
      c.annotationTap(1, 0.75, tolS: 0.01);
      await tester.pump();
      final ticks = [
        for (final l in callsNamed(paint(tester), #drawLine))
          if ((l.positionalArguments[0] as Offset).dy == 36 + 36 * 0.35)
            (
              (l.positionalArguments[0] as Offset).dx,
              (l.positionalArguments[1] as Offset).dy,
              (l.positionalArguments[2] as Paint).strokeWidth,
            ),
      ];
      expect(ticks, [(144.0, 72.0, 1.0), (344.0, 72.0, 2.5)]);
    });

    testWidgets('the drag time label flips at the right edge', (tester) async {
      final c = _controller();
      await _pump(tester, c);
      c.startAnnotationDrag(0, 1, isPoint: false);
      c.updateAnnotationDrag(0.3);
      await tester.pump();
      RRect label() =>
          callsNamed(paint(tester), #drawRRect).single.positionalArguments[0]
              as RRect;
      // 0.3 s is at x = 164; the label starts 14 px to its right.
      expect(label().left, closeTo(164 + 14, 1e-6));
      c.updateAnnotationDrag(0.98);
      await tester.pump();
      // x = 436: no room on the right.
      expect(label().right, closeTo(436 - 14, 1e-6));
      c.endAnnotationDrag(commit: false);
    });
  });

  testWidgets('a boundary made at the cursor is drawn over it', (tester) async {
    final c = _controller();
    await _pump(tester, c);
    c.cursorTimeS = 0.3;
    c.annotationInsertAtCursor();
    await tester.pump();
    final lines = [
      for (final call in callsNamed(
        recordPaint(painterNamed(tester, '_TierPainter'), const Size(444, 72)),
        #drawLine,
      ))
        if ((call.positionalArguments[0] as Offset).dx == 44 + 0.3 * 400)
          call.positionalArguments[2] as Paint,
    ];
    final colors = Theme.of(tester.element(find.byType(TierView))).colorScheme;
    expect(lines, hasLength(2));
    expect(lines.last.color, sameColor(colors.primary));
    expect(lines.last.strokeWidth, greaterThan(lines.first.strokeWidth));
  });
}
