import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/readout_panel.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart';
import 'package:openphon/src/ui/analysis/tier_view.dart';
import 'package:openphon/src/ui/analysis/tool_button.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';

import 'support/editor_screen.dart';

double _plotHeight(WidgetTester tester) =>
    tester.getSize(find.byType(SpectrogramView)).height - kTimeAxisHeight;

/// The system keyboard, which also covers the gesture bar.
void _openKeyboard(WidgetTester tester, double height) {
  tester.view.viewInsets = FakeViewPadding(bottom: height);
  tester.view.padding = const FakeViewPadding(top: 24);
}

/// Double tap on the first label of a tier.
Future<void> _editLabel(WidgetTester tester, int tier) async {
  final strip = tester.getTopLeft(find.byType(TierView));
  final at = strip + Offset(kFreqAxisWidth + 40, (tier + 0.5) * kTierHeight);
  await tester.tapAt(at);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tapAt(at);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUpAll(loadRoboto);
  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  for (final (name, windows, one, three) in [
    ('sideways', const [Size(780, 360), Size(640, 360)], 90, 60),
    ('sideways on the smallest phone', const [Size(568, 320)], 60, 25),
    ('upright', const [Size(360, 780), Size(320, 568)], 52, 52),
  ]) {
    testWidgets('$name, the plot stays readable and every tab fits', (
      tester,
    ) async {
      for (final window in windows) {
        for (final language in ['en', 'es']) {
          for (final (count, least) in [(1, one), (3, three)]) {
            for (final scale in [1.0, 1.3, 2.0]) {
              final c = longRecording();
              await pumpEditorScreen(
                tester,
                c,
                db: db,
                window: window,
                textScale: scale,
                language: language,
              );
              c
                ..annotation = tiers(count, 1205)
                ..setCursor(0.01, freqHz: 1500)
                ..setSelection(const TimeSelection(0.1, 754.4));
              final reason = '$language $window, $count tiers, text $scale';
              for (final tab in ToolTab.values) {
                await showTab(tester, tab);
                expect(tester.takeException(), isNull, reason: '$tab $reason');
                expect(
                  _plotHeight(tester),
                  greaterThanOrEqualTo(least),
                  reason: '$tab $reason',
                );
                final screen = Offset.zero & window;
                final tools = find.byType(ToolButton);
                for (final part in [
                  find.byType(SegmentedButton<ToolTab>),
                  tools.first,
                ]) {
                  final r = tester.getRect(part);
                  expect(screen.contains(r.topLeft), isTrue, reason: reason);
                  expect(
                    screen.contains(r.bottomRight - const Offset(1, 1)),
                    isTrue,
                    reason: '$tab $reason',
                  );
                }
              }
              await tester.pumpWidget(const SizedBox());
              await tester.pump(const Duration(milliseconds: 200));
            }
          }
        }
      }
    });
  }

  testWidgets('sideways the controls stand beside the plots', (tester) async {
    final c = longRecording();
    await pumpEditorScreen(tester, c, db: db, window: const Size(780, 360));
    final plots = tester.getRect(find.byType(SpectrogramView));
    final controls = tester.getRect(find.byType(TransportBar));
    expect(controls.left, greaterThanOrEqualTo(plots.right));
    expect(controls.top, lessThan(plots.top));
  });

  for (final (name, window, keyboard) in [
    ('sideways', const Size(780, 360), 200.0),
    ('upright', const Size(360, 780), 280.0),
    ('upright on a small phone', const Size(320, 568), 260.0),
  ]) {
    testWidgets('$name: label and plot above the keyboard', (tester) async {
      final c = longRecording();
      await pumpEditorScreen(tester, c, db: db, window: window);
      c.annotation = tiers(3, 1205);
      c.notifyListeners();
      await tester.pump();
      await _editLabel(tester, 1);
      _openKeyboard(tester, keyboard);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final field = tester.getRect(find.byType(TextField));
      final strip = tester.getRect(
        find.ancestor(
          of: find.byType(TierView),
          matching: find.byType(Scrollbar),
        ),
      );
      expect(field.top, greaterThanOrEqualTo(strip.top - 2));
      expect(field.bottom, lessThanOrEqualTo(strip.bottom + 2));
      expect(strip.bottom, lessThanOrEqualTo(window.height - keyboard));
      expect(_plotHeight(tester), greaterThan(35));
      expect(find.byTooltip('Play'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'typed');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(c.annotation!.doc.toTextGrid().tiers[1].texts.first, 'typed');
    });
  }

  testWidgets('rotation keeps the label and the tab', (tester) async {
    final c = longRecording();
    await pumpEditorScreen(tester, c, db: db, window: const Size(360, 780));
    c.newAnnotation();
    await showTab(tester, ToolTab.annotate);
    await _editLabel(tester, 0);
    await tester.enterText(find.byType(TextField), 'half ty');
    tester.view.physicalSize = const Size(780, 360);
    await tester.pumpAndSettle();
    expect(find.text('half ty'), findsOneWidget);
    expect(find.byTooltip('Insert boundary at cursor'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the values are read as one item', (tester) async {
    final handle = tester.ensureSemantics();
    final c = longRecording();
    await pumpEditorScreen(tester, c, db: db, window: const Size(780, 360));
    c.setCursor(0.01);
    await tester.pump();
    expect(
      tester.getSemantics(find.byType(ReadoutPanel)).label,
      stringContainsInOrder(['Cursor 0.010 s', 'F0 200.0 Hz', 'F1 512 Hz']),
    );
    handle.dispose();
  });
}
