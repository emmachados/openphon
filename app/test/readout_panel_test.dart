import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/ui/analysis/readout_panel.dart';

import 'analysis_harness.dart';

// Three tracks from 0: F0 every 10 ms, intensity every 8, formants every 6.25.
TestController _controller() {
  final c = TestController()..durationS = 1;
  c.f0Track = f0Data(frameTimes(5), [100, 182.46, 0, 250, 0]);
  c.intensityTrack = intensityData(frameTimes(5, step: 0.008), [
    40,
    50,
    67.84,
    -300,
    double.nan,
  ]);
  c.formantTrack = formantData(frameTimes(4, step: 0.00625), [
    [400, 1400, 2400, 3400, 4400],
    [450, 1450, 2450, 3450, 4450],
    [512.34, 0, 2533.5, 3500, 4500],
    [600, 1600, 2600, 3600, 4600],
  ]);
  return c;
}

Future<void> _pump(WidgetTester tester, TestController c) =>
    tester.pumpWidget(localizedApp(ReadoutPanel(controller: c)));

List<String> _items(WidgetTester tester) => [
  for (final t in tester.widgetList<Text>(
    find.descendant(of: find.byType(Wrap), matching: find.byType(Text)),
  ))
    t.data!,
];

void main() {
  testWidgets('before a tap the panel shows the hint', (tester) async {
    await _pump(tester, _controller());
    expect(find.text('Tap the spectrogram to read values'), findsOneWidget);
    expect(find.byType(Wrap), findsNothing);
  });

  testWidgets('values come from the nearest frame', (tester) async {
    final c = _controller();
    await _pump(tester, c);
    // F0 frame 1 (10 ms), intensity frame 2 (16 ms), formant frame 2 (12.5 ms).
    c.setCursor(0.0137, freqHz: 1234.4);
    await tester.pump();
    expect(_items(tester), [
      'Cursor 0.014 s, 1234 Hz',
      'F0 182.5 Hz',
      'Intensity 67.8 dB',
      'F1 512 Hz',
      'F2 —',
      'F3 2534 Hz',
    ]);
  });

  testWidgets('unvoiced, silent and missing values are marked, not zero', (
    tester,
  ) async {
    final c = _controller();
    await _pump(tester, c);
    // F0 frame 2 is unvoiced, intensity frame 3 is below -250 dB, and the tap
    // gave no frequency.
    c.setCursor(0.0213);
    await tester.pump();
    expect(_items(tester).take(3), [
      'Cursor 0.021 s',
      'F0 unvoiced',
      'Intensity —',
    ]);
    // Intensity frame 4 is NaN; the formants end before 31 ms.
    c.setCursor(0.031);
    await tester.pump();
    expect(_items(tester), ['Cursor 0.031 s', 'F0 250.0 Hz', 'Intensity —']);
  });

  testWidgets('F0 is unvoiced only where a frame says so', (tester) async {
    final c = _controller();
    await _pump(tester, c);
    c.setCursor(0.02);
    await tester.pump();
    expect(_items(tester), contains('F0 unvoiced'));
    // After the last frame, while the track loads and after a failure.
    c.setCursor(0.5);
    await tester.pump();
    expect(_items(tester), contains('F0 —'));
    c.f0Track = null;
    c.setCursor(0.02);
    await tester.pump();
    expect(_items(tester), contains('F0 —'));
  });

  testWidgets('formants are left out where the plot has no dots', (
    tester,
  ) async {
    final c = _controller()
      ..intensityTrack = intensityData(frameTimes(5, step: 0.008), [
        13.7,
        69,
        70,
        41,
        39,
      ]);
    await _pump(tester, c);
    Future<List<String>> formantsAt(double t) async {
      c.setCursor(t);
      await tester.pump();
      return [
        for (final s in _items(tester))
          if (RegExp(r'^F[1-9]').hasMatch(s)) s,
      ];
    }

    expect(await formantsAt(0), ['F1 —', 'F2 —', 'F3 —']);
    expect(await formantsAt(0.0125), ['F1 512 Hz', 'F2 —', 'F3 2534 Hz']);
    // 29 dB below the loudest frame.
    expect(await formantsAt(0.0188), ['F1 600 Hz', 'F2 1600 Hz', 'F3 2600 Hz']);
  });

  testWidgets('at most three formants are listed', (tester) async {
    final c = _controller();
    await _pump(tester, c);
    c.setCursor(0.0);
    await tester.pump();
    expect(_items(tester).where((s) => s.startsWith('F') && s[1] != '0'), [
      'F1 400 Hz',
      'F2 1400 Hz',
      'F3 2400 Hz',
    ]);
  });

  testWidgets('without tracks only the time shows', (tester) async {
    final c = TestController()..durationS = 1;
    await _pump(tester, c);
    c.setCursor(0.5);
    await tester.pump();
    final items = _items(tester);
    expect(items.first, 'Cursor 0.500 s');
    expect(items, contains('Intensity —'));
    expect(items.where((s) => RegExp(r'^F[1-9]').hasMatch(s)), isEmpty);
  });

  for (final brightness in Brightness.values) {
    testWidgets('the formant colors are outlined on ${brightness.name}', (
      tester,
    ) async {
      final scheme = ColorScheme.fromSeed(
        seedColor: Colors.teal,
        brightness: brightness,
      );
      final c = _controller();
      await tester.pumpWidget(
        localizedApp(
          theme: ThemeData(colorScheme: scheme),
          ReadoutPanel(controller: c),
        ),
      );
      c.setCursor(0);
      await tester.pump();
      final dots = [
        for (final box in tester.widgetList<Container>(
          find.descendant(
            of: find.byType(ReadoutPanel),
            matching: find.byType(Container),
          ),
        ))
          if (box.decoration case final BoxDecoration d) d,
      ];
      expect(dots, hasLength(3));
      for (final d in dots) {
        final (a, b) = (
          (d.border! as Border).top.color.computeLuminance(),
          scheme.surface.computeLuminance(),
        );
        final contrast = a > b
            ? (a + 0.05) / (b + 0.05)
            : (b + 0.05) / (a + 0.05);
        expect(contrast, greaterThan(3));
      }
    });
  }

  for (final (name, width, expanded) in [
    ('phone', 400.0, false),
    ('tablet', 1000.0, true),
  ]) {
    testWidgets('$name width uses the ${expanded ? 'dense' : 'larger'} '
        'text style with tabular figures', (tester) async {
      setWindowSize(tester, Size(width, 800));
      final c = _controller();
      await _pump(tester, c);
      c.setCursor(0.0137);
      await tester.pump();
      final theme = Theme.of(tester.element(find.byType(ReadoutPanel)));
      final style = tester.widget<Text>(find.text('Cursor 0.014 s')).style!;
      final base = expanded
          ? theme.textTheme.labelMedium!
          : theme.textTheme.titleSmall!;
      expect(style.fontSize, base.fontSize);
      expect(style.fontWeight, base.fontWeight);
      expect(style.fontFeatures, const [FontFeature.tabularFigures()]);
    });
  }
}
