import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart' hide Interval;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations_en.dart';
import 'package:openphon/l10n/app_localizations_es.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/annotation/annotation_editor.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart'
    show kFreqAxisWidth;
import 'package:openphon/src/ui/analysis/tier_view.dart';

AnalysisController _controller() {
  final c = AnalysisController(
    Recording(
      id: 1,
      name: 'r',
      relativePath: 'r.wav',
      createdAt: DateTime(2026),
      sampleRate: 44100,
      channels: 1,
    ),
  );
  c.durationS = 1.0;
  c.annotation = AnnotationEditor(
    AnnotationDoc(
      xmin: 0,
      xmax: 1,
      tiers: const [
        IntervalTierModel(
          name: 'seg',
          intervals: [Interval(0, 0.5, 'a'), Interval(0.5, 1, 'b')],
        ),
      ],
    ),
  );
  return c;
}

Future<void> _pump(WidgetTester tester, AnalysisController c) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Center(
          child: SizedBox(
            // A plot of 400 px for 1 s: 2.5 ms per px.
            width: kFreqAxisWidth + 400,
            child: TierView(controller: c),
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('drag time label formats with ms precision', () {
    expect(dragTimeLabel(0.5, AppLocalizationsEn()), '0.500 s');
    expect(dragTimeLabel(12.3456, AppLocalizationsEn()), '12.346 s');
    expect(dragTimeLabel(12.3456, AppLocalizationsEs()), '12,346 s');
  });

  testWidgets('dragging a boundary shows the floating time label', (
    tester,
  ) async {
    final c = _controller();
    await _pump(tester, c);
    final strip = tester.getTopLeft(find.byType(TierView));
    final onBoundary = strip + Offset(kFreqAxisWidth + 200, 10);
    final gesture = await tester.startGesture(
      onBoundary,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(c.annotationDrag, isNotNull);
    // The time of the painted label.
    expect(c.annotationDrag!.timeS, closeTo(0.65, 0.02));
    await gesture.up();
    await tester.pump();
    expect(c.annotationDrag, isNull);
  });

  // The boundary at 0.5 s is at x = kFreqAxisWidth + 200. A tap 18 px away is
  // outside the 8 px of the mouse and inside the 24 px of a finger.
  testWidgets('finger taps get a wider boundary hit slop than mouse', (
    tester,
  ) async {
    final c = _controller();
    await _pump(tester, c);
    final strip = tester.getTopLeft(find.byType(TierView));
    final nearBoundary = strip + Offset(kFreqAxisWidth + 200 + 18, 10);

    await tester.tapAt(nearBoundary, kind: PointerDeviceKind.mouse);
    // Past the double-tap window.
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.annotationHit, isNull);
    expect(c.selection, isNotNull);

    await tester.tapAt(nearBoundary, kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.annotationHit, isNotNull);
    expect(c.annotationHit!.index, 1);
  });
}
