import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/ui/analysis/settings_sheet.dart';

import 'analysis_harness.dart';

/// Opens the settings for [current]. The returned function reads the result.
Future<AnalysisSettings? Function()> _open(
  WidgetTester tester, {
  AnalysisSettings current = const AnalysisSettings(),
  Size window = const Size(800, 900),
}) async {
  setWindowSize(tester, window);
  AnalysisSettings? result;
  await tester.pumpWidget(
    localizedApp(
      // The glyphs of the test font are too wide for the 480 px of the dialog.
      textScale: 0.6,
      Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () async =>
                result = await showAnalysisSettings(context, current),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return () => result;
}

/// The first field with [label]: the pitch "Ceiling" is before the formant one.
Finder _field(String label) => find.widgetWithText(TextField, label).first;

Future<void> _enter(WidgetTester tester, String label, String text) async {
  await tester.ensureVisible(_field(label));
  await tester.enterText(_field(label), text);
}

String _text(WidgetTester tester, String label) =>
    tester.widget<TextField>(_field(label)).controller!.text;

void main() {
  testWidgets('compact windows get a bottom sheet, expanded ones a dialog', (
    tester,
  ) async {
    await _open(tester, window: const Size(839, 900));
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await _open(tester, window: const Size(840, 900));
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('fields start from the current settings, in ms for times', (
    tester,
  ) async {
    await _open(
      tester,
      current: const AnalysisSettings(
        spectrogramWindowS: 0.0075,
        pitchFloorHz: 75.5,
        trackTimeStepS: 0.005,
      ),
    );
    expect(_text(tester, 'Window length'), '7.5');
    expect(_text(tester, 'Floor'), '75.5');
    expect(_text(tester, 'Time step'), '5');
    expect(_text(tester, 'Max frequency'), '5000');
  });

  testWidgets('a decimal comma is accepted', (tester) async {
    final result = await _open(tester);
    await _enter(tester, 'Window length', '2,5');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(result()!.spectrogramWindowS, closeTo(0.0025, 1e-12));
  });

  testWidgets('a ceiling below the floor is an error', (tester) async {
    final result = await _open(tester);
    await _enter(tester, 'Floor', '300');
    await _enter(tester, 'Ceiling', '300');
    await tester.ensureVisible(find.text('Apply'));
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(
      find.text('Pitch ceiling must be greater than pitch floor.'),
      findsOneWidget,
    );
    expect(find.text('Apply'), findsOneWidget);
    expect(result(), isNull);
  });

  testWidgets('text in a number field is an error', (tester) async {
    final result = await _open(tester);
    await _enter(tester, 'Dynamic range', 'loud');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a number'), findsOneWidget);
    expect(result(), isNull);
  });

  for (final (field, typed, range) in [
    // Five and a half thousand with a point, read as 5.5.
    ('Max frequency', '5.500', '500 to 22050'),
    ('Max frequency', '5,500', '500 to 22050'),
    ('Window length', '9999', '1 to 100'),
    ('Floor', '0', '30 to 800'),
  ]) {
    testWidgets('$field $typed is reported and left as typed', (tester) async {
      final result = await _open(tester);
      await _enter(tester, field, typed);
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.text(range), findsOneWidget);
      expect(_text(tester, field), typed);
      expect(result(), isNull);
    });
  }

  testWidgets('an error is scrolled into view', (tester) async {
    final result = await _open(tester, window: const Size(360, 480));
    await _enter(tester, 'Time step', '0');
    await tester.ensureVisible(_field('Window length'));
    await tester.pumpAndSettle();
    expect(find.text('1 to 100').hitTestable(), findsNothing);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('1 to 100').hitTestable(), findsOneWidget);
    expect(result(), isNull);
  });

  testWidgets('the adult female preset prefills its ranges', (tester) async {
    final result = await _open(tester);
    await tester.tap(find.text('Adult female'));
    await tester.pump();
    expect(_text(tester, 'Floor'), '100');
    expect(_text(tester, 'Ceiling'), '500');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(result()!.pitchFloorHz, 100);
    expect(result()!.pitchCeilingHz, 500);
    expect(result()!.formantCeilingHz, 5500);
  });

  testWidgets('the adult male preset prefills its ranges', (tester) async {
    final result = await _open(
      tester,
      current: const AnalysisSettings(pitchFloorHz: 150, pitchCeilingHz: 800),
    );
    await tester.tap(find.text('Adult male'));
    await tester.pump();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(result()!.pitchFloorHz, 75);
    expect(result()!.pitchCeilingHz, 300);
    expect(result()!.formantCeilingHz, 5000);
  });

  testWidgets('the formant count comes from the dropdown', (tester) async {
    final result = await _open(tester);
    final dropdown = find.byType(DropdownButtonFormField<int>);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('4').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(result()!.maxFormants, 4);
  });

  testWidgets('the bandwidth filter changes only by switch or reset', (
    tester,
  ) async {
    final toggle = find.byType(Switch);
    bool shown() => tester.widget<Switch>(toggle).value;
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    const presets = ['Adult male', 'Adult female', 'Child'];
    var result = await _open(tester);
    expect(shown(), isFalse);
    for (final preset in presets) {
      await tap(find.text(preset));
      expect(shown(), isFalse, reason: preset);
    }
    await tap(find.text('Discard formants with a bandwidth over 400 Hz'));
    expect(shown(), isTrue);
    await tap(find.text('Apply'));
    expect(result()!.formantBandwidthFilter, isTrue);

    result = await _open(tester, current: result()!);
    expect(shown(), isTrue);
    for (final preset in presets) {
      await tap(find.text(preset));
      expect(shown(), isTrue, reason: preset);
    }
    await tap(find.text('Reset to defaults'));
    expect(shown(), isFalse);
    await tap(find.text('Apply'));
    expect(result()!.formantBandwidthFilter, isFalse);
  });

  testWidgets('reset fills in the defaults for Apply; cancel returns nothing', (
    tester,
  ) async {
    var result = await _open(
      tester,
      current: const AnalysisSettings(pitchFloorHz: 120, maxFormants: 4),
    );
    await tester.tap(find.text('Reset to defaults'));
    await tester.pumpAndSettle();
    expect(result(), isNull);
    expect(_text(tester, 'Floor'), '75');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(result()!.pitchFloorHz, 75);
    expect(result()!.maxFormants, 5);

    result = await _open(
      tester,
      current: const AnalysisSettings(pitchFloorHz: 120),
    );
    await _enter(tester, 'Floor', '90');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(result(), isNull);
  });
}
