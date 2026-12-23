import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/analysis/analysis_track_loader.dart';

import 'support/fake_rust.dart';

void main() {
  const settings = AnalysisSettings(
    trackTimeStepS: 0.005,
    pitchFloorHz: 100,
    pitchCeilingHz: 500,
    intensityMinPitchHz: 80,
    maxFormants: 4,
    formantCeilingHz: 5000,
    formantBandwidthFilter: true,
  );

  test('each track request carries its own settings to the sound', () async {
    final sound = FakeSound();
    final loader = SoundAnalysisTrackLoader(sound);
    final pitch = await loader.pitch(settings);
    final intensity = await loader.intensity(settings);
    final formants = await loader.formants(settings);
    expect(sound.requests, [
      'pitch 0.005 100.0 500.0',
      'intensity 0.005 80.0',
      'formants 0.005 4 5000.0 400.0',
    ]);
    expect(pitch, same(sound.candidates));
    expect(intensity.db, hasLength(3));
    expect(formants.maxFormants, 3);
  });

  test('defaults reach the sound unchanged', () async {
    final sound = FakeSound();
    final loader = SoundAnalysisTrackLoader(sound);
    await loader.pitch(const AnalysisSettings());
    await loader.intensity(const AnalysisSettings());
    await loader.formants(const AnalysisSettings());
    expect(sound.requests, [
      'pitch 0.01 75.0 600.0',
      'intensity 0.01 100.0',
      'formants 0.01 5 5500.0 null',
    ]);
  });
}
