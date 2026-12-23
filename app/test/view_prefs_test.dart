import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/view_prefs.dart';
import 'package:openphon/src/data/app_prefs.dart';

void main() {
  test('map round-trip preserves every field', () {
    const prefs = ViewPrefs(
      showSpectrogram: false,
      showIntensity: false,
      pitchColor: 0xFF0072B2,
      formantColor: 0xFFD55E00,
      intensityColor: 0xFFE69F00,
      markScale: 1.5,
    );
    expect(ViewPrefs.fromMap(prefs.toMap()), prefs);
  });

  test('defaults match the classic hard-coded colors', () {
    const d = ViewPrefs();
    expect(d.pitchColor, 0xFF1565C0);
    expect(d.formantColor, ViewPrefs.perFormant);
    expect(d.intensityColor, 0xFF9E9D24);
    expect(d.markScale, 1.0);
    expect(
      d.showSpectrogram && d.showPitch && d.showFormants && d.showIntensity,
      isTrue,
    );
  });

  test('six formants, the most the analysis finds, have six colors', () {
    for (final prefs in [
      const ViewPrefs(),
      const ViewPrefs().withOkabeItoPreset(),
    ]) {
      expect(prefs.formants.toSet(), hasLength(6));
      expect(prefs.formants, isNot(contains(prefs.pitch)));
      expect(prefs.formants, isNot(contains(prefs.intensity)));
    }
  });

  test('old files keep only a chosen formant color', () {
    ViewPrefs read(Map<String, Object> m) => ViewPrefs.fromMap(m);
    for (final old in [ViewPrefs.classicRed, ViewPrefs.okabeVermillion]) {
      expect(read({'formantColor': old}).formantColor, ViewPrefs.perFormant);
    }
    expect(read({'formantColor': 0xFF009E73}).formants, hasLength(1));
    final chosen = const ViewPrefs().copyWith(
      formantColor: ViewPrefs.classicRed,
    );
    expect(read(chosen.toMap()), chosen);
  });

  test('fromMap tolerates missing and wrongly typed keys', () {
    final parsed = ViewPrefs.fromMap({
      'showPitch': 'yes',
      'pitchColor': 'blue',
      'markScale': '2',
      'unknownFutureKey': 42,
    });
    expect(parsed, const ViewPrefs());
    // Clamped.
    expect(ViewPrefs.fromMap({'markScale': 99}).markScale, 3.0);
  });

  test('presets change colors/scale but preserve visibility', () {
    const hidden = ViewPrefs(showIntensity: false, showSpectrogram: false);
    final okabe = hidden.withOkabeItoPreset();
    expect(okabe.pitchColor, ViewPrefs.okabeBlue);
    expect(okabe.formantColor, ViewPrefs.perFormant);
    expect(okabe.formants.first.toARGB32(), ViewPrefs.okabeVermillion);
    expect(okabe.showIntensity, isFalse);
    expect(okabe.showSpectrogram, isFalse);
    expect(hidden.withHighVisibilityPreset().markScale, 1.5);
    expect(
      okabe.withClassicPreset().copyWith(
        showIntensity: true,
        showSpectrogram: true,
      ),
      const ViewPrefs(),
    );
  });

  test('AppPrefs persists and reloads view prefs', () async {
    final dir = await Directory.systemTemp.createTemp('openphon_prefs_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/prefs.json');

    final prefs = AppPrefs(fileOverride: file);
    await prefs.setViewPrefs(
      const ViewPrefs(showFormants: false, markScale: 1.25),
    );

    final reloaded = AppPrefs(fileOverride: file);
    await reloaded.load();
    expect(reloaded.viewPrefs.showFormants, isFalse);
    expect(reloaded.viewPrefs.markScale, 1.25);
    expect(reloaded.viewPrefs.showPitch, isTrue);

    await file.writeAsString(jsonEncode({'viewPrefs': 'garbage'}));
    final corrupt = AppPrefs(fileOverride: file);
    await corrupt.load();
    expect(corrupt.viewPrefs, const ViewPrefs());
  });

  test('track colours and hashing follow the stored values', () {
    const prefs = ViewPrefs(
      pitchColor: 0xFF009E73,
      formantColor: 0xFFCC79A7,
      intensityColor: ViewPrefs.okabeOrange,
    );
    expect(prefs.pitch, const Color(0xFF009E73));
    expect(prefs.formants, const [Color(0xFFCC79A7)]);
    expect(prefs.intensity, const Color(ViewPrefs.okabeOrange));
    expect(prefs.hashCode, ViewPrefs.fromMap(prefs.toMap()).hashCode);
    expect({
      const ViewPrefs(),
      const ViewPrefs().withClassicPreset(),
      prefs,
    }, hasLength(2));
    expect(prefs == prefs.copyWith(markScale: 1.25), isFalse);
  });
}
