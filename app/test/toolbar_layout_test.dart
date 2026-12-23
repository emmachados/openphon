import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/ui/analysis/tool_button.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';

import 'analysis_harness.dart';
import 'support/editor_screen.dart';

Future<void> _pump(
  WidgetTester tester,
  TestController c, {
  required double width,
  double textScale = 1,
  bool side = false,
}) async {
  setWindowSize(tester, Size(width, 900));
  await tester.pumpWidget(
    localizedApp(
      textScale: textScale,
      Align(
        alignment: Alignment.topLeft,
        child: TransportBar(controller: c, prefs: MemoryPrefs(), side: side),
      ),
    ),
  );
}

Finder get _clock => find.textContaining('20:05.00');

void main() {
  setUpAll(loadRoboto);

  for (final scale in [0.85, 1.0, 1.3, 2.0]) {
    testWidgets('the clock is legible with text at $scale', (tester) async {
      for (final (width, side) in [
        (256.0, true),
        (300.0, true),
        for (final w in [320.0, 360.0, 411.0, 480.0, 600.0, 660.0]) (w, false),
        for (final w in [760.0, 776.0, 840.0, 919.0, 1200.0]) (w, false),
      ]) {
        final c = longRecording();
        await c.open();
        await _pump(tester, c, width: width, textScale: scale, side: side);
        final before = tester.getSize(find.byType(TransportBar));
        c.setSelection(const TimeSelection(0.1, 754.4));
        await tester.pump();
        final reason = '$width dp${side ? ' beside the plots' : ''}';
        expect(tester.takeException(), isNull, reason: reason);
        expect(
          paintedFontSize(tester, _clock),
          greaterThanOrEqualTo(scale > 1 ? 14 * 1.15 : 12.5 * scale),
          reason: reason,
        );
        expect(
          tester.getSize(find.byType(TransportBar)),
          before,
          reason: 'a selection moves nothing at $reason',
        );
        await tester.pumpWidget(const SizedBox());
      }
    });
  }

  testWidgets('tabs and tools are as big as a fingertip', (tester) async {
    for (final width in [360.0, 411.0]) {
      final c = longRecording();
      await c.open();
      c
        ..newAnnotation()
        ..setSelection(const TimeSelection(0.1, 0.4));
      await _pump(tester, c, width: width);
      final tabs = tester.getSize(find.byType(SegmentedButton<ToolTab>));
      expect(tabs.height, greaterThanOrEqualTo(48));
      expect(tabs.width / 4, greaterThanOrEqualTo(48));
      final rate = tester.getSize(find.byType(PopupMenuButton<double>));
      expect(rate.height, 48);
      expect(rate.width, width < 380 ? 40 : 48);
      for (final tab in ToolTab.values) {
        await showTab(tester, tab);
        for (final type in [ToolButton, ToolMenu]) {
          for (final e in find.byType(type).evaluate()) {
            expect(e.size!.width, greaterThanOrEqualTo(48));
            expect(e.size!.height, greaterThanOrEqualTo(48));
          }
        }
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('menus are announced as buttons', (tester) async {
    final handle = tester.ensureSemantics();
    final c = longRecording();
    await c.open();
    await _pump(tester, c, width: 411);
    for (final (tab, name) in [
      (ToolTab.view, 'Playback speed'),
      (ToolTab.view, 'Layers'),
      (ToolTab.annotate, 'TextGrid'),
    ]) {
      await showTab(tester, tab);
      expect(
        tester.getSemantics(find.byTooltip(name)),
        isSemantics(isButton: true, tooltip: name, hasTapAction: true),
      );
    }
    handle.dispose();
  });

  testWidgets('unsaved annotations are marked and announced in every tab', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final c = longRecording();
    await c.open();
    await _pump(tester, c, width: 411);
    Badge mark() => tester.widget<Badge>(
      find.ancestor(of: find.text('Annotate'), matching: find.byType(Badge)),
    );
    expect(mark().isLabelVisible, isFalse);
    c.newAnnotation();
    await tester.pump();
    for (final tab in ToolTab.values) {
      await showTab(tester, tab);
      expect(mark().isLabelVisible, isTrue);
      expect(
        find.bySemanticsLabel('Annotate, unsaved changes'),
        findsOneWidget,
      );
    }
    await showTab(tester, ToolTab.annotate);
    expect(find.byTooltip('TextGrid, unsaved changes'), findsOneWidget);
    c.annotation!.markSaved();
    c.setCursor(0);
    await tester.pump();
    expect(mark().isLabelVisible, isFalse);
    handle.dispose();
  });
}
