import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations_en.dart';
import 'package:openphon/l10n/app_localizations_es.dart';
import 'package:openphon/src/audio/recorder_service.dart';
import 'package:openphon/src/rust/api/core.dart' show QualityData;
import 'package:openphon/src/ui/tile_meta.dart';

void main() {
  final l10n = AppLocalizationsEn();
  QualityData data(double clip, double? snr, {double peak = -6}) =>
      QualityData(peakDbfs: peak, clippedPct: clip, estSnrDb: snr);
  String quality(double clip, double? snr, {double peak = -6}) =>
      formatQuality(data(clip, snr, peak: peak), l10n).join(', ');

  test('durations carry their units', () {
    String en(int ms) => formatDuration(ms, l10n);
    expect(en(0), '0.0 s');
    expect(en(1400), '1.4 s');
    expect(en(9949), '9.9 s');
    expect(en(9950), '10 s');
    expect(en(59600), '1 min');
    expect(en(65000), '1 min 5 s');
    expect(en(3599600), '1 h');
    expect(en(3720000), '1 h 2 min');
    expect(en(7199000), '2 h');
    expect(formatDuration(1400, AppLocalizationsEs()), '1,4 s');
  });

  test('sampling rates are given in kHz without padding', () {
    expect(formatSampleRate(16000, l10n), '16 kHz');
    expect(formatSampleRate(10000, l10n), '10 kHz');
    expect(formatSampleRate(22050, l10n), '22.05 kHz');
    expect(formatSampleRate(44100, l10n), '44.1 kHz');
    expect(formatSampleRate(11025, l10n), '11.025 kHz');
  });

  group('formatQuality', () {
    test('nothing to show yields nothing', () {
      expect(formatQuality(null, l10n), isEmpty);
      expect(quality(0.0, null), isEmpty);
      expect(quality(0.01, null), isEmpty); // below display threshold
    });

    test('snr alone', () {
      expect(quality(0.0, 33.6), 'SNR ~34 dB');
    });

    test('clip alone, one decimal under 10%', () {
      expect(quality(1.23, null), '1.2% clipped');
    });

    test('clip rounds to integers at 10% and above', () {
      expect(quality(23.4, null), '23% clipped');
    });

    test('both figures joined', () {
      expect(quality(0.5, 12.2), '0.5% clipped, SNR ~12 dB');
    });

    test('an SNR against digital silence is not a figure', () {
      expect(quality(0, 96), isEmpty);
      expect(quality(0.5, 96), '0.5% clipped');
    });

    test('a recording without signal is named as such', () {
      expect(quality(0, 96, peak: -84), 'almost silent');
      expect(quality(0, 5, peak: -61), 'almost silent');
      expect(quality(0, null, peak: -120), 'almost silent');
      expect(quality(0, 30, peak: -59), 'SNR ~30 dB');
    });
  });

  group('isPoorQuality', () {
    test('clean recording is not poor', () {
      expect(isPoorQuality(data(0, 40)), isFalse);
      expect(isPoorQuality(null), isFalse);
    });

    test('clipping flags poor', () {
      expect(isPoorQuality(data(0.1, 40)), isTrue);
    });

    test('low snr flags poor', () {
      expect(isPoorQuality(data(0, 10)), isTrue);
    });

    test('no signal flags poor', () {
      expect(isPoorQuality(data(0, 96, peak: -84)), isTrue);
    });
  });

  group('clipIndicatorActive', () {
    final t0 = DateTime(2026, 1, 1, 12);

    test('unlit with no clip seen', () {
      expect(clipIndicatorActive(null, t0), isFalse);
    });

    test('lit within the hold window', () {
      expect(
        clipIndicatorActive(t0, t0.add(const Duration(seconds: 1))),
        isTrue,
      );
    });

    test('retires after the hold window', () {
      expect(
        clipIndicatorActive(t0, t0.add(const Duration(seconds: 3))),
        isFalse,
      );
    });
  });
}
