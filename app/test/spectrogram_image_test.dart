import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/spectrogram_image.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;

/// [db] is `db[frame][bin]`, bin 0 = 0 Hz.
rust.SpectrogramData _data(
  List<List<double>> db, {
  double firstTimeS = 0.1,
  double timeStepS = 0.002,
  double freqStepHz = 50,
}) => rust.SpectrogramData(
  nFrames: db.length,
  nBins: db.isEmpty ? 0 : db.first.length,
  firstTimeS: firstTimeS,
  timeStepS: timeStepS,
  freqStepHz: freqStepHz,
  valuesDb: Float32List.fromList([for (final f in db) ...f]),
);

/// Gray level of each pixel, rows top-down. The pixels must be opaque gray.
Future<List<List<int>>> _gray(ui.Image image) async {
  final bytes = (await image.toByteData())!;
  return [
    for (var y = 0; y < image.height; y++)
      [
        for (var x = 0; x < image.width; x++)
          () {
            final o = (y * image.width + x) * 4;
            final r = bytes.getUint8(o);
            expect(bytes.getUint8(o + 1), r);
            expect(bytes.getUint8(o + 2), r);
            expect(bytes.getUint8(o + 3), 255);
            return r;
          }(),
      ],
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('no frames or no bins yields no image', () async {
    expect(
      await buildSpectrogramImage(
        _data([]),
        dynamicRangeDb: 70,
        maxFreqHz: 5000,
      ),
      isNull,
    );
    expect(
      await buildSpectrogramImage(
        _data([[], []]),
        dynamicRangeDb: 70,
        maxFreqHz: 5000,
      ),
      isNull,
    );
  });

  test('one column per frame, one row per bin', () async {
    final img = (await buildSpectrogramImage(
      _data(List.generate(3, (_) => [0.0, 0, 0, 0])),
      dynamicRangeDb: 70,
      maxFreqHz: 5000,
    ))!;
    addTearDown(img.dispose);
    expect(img.image.width, 3);
    expect(img.image.height, 4);
    // Frames at 0.100, 0.102, 0.104 s, each with half a step on both sides.
    expect(img.t0, closeTo(0.099, 1e-12));
    expect(img.t1, closeTo(0.105, 1e-12));
    // Bins 0..3 every 50 Hz.
    expect(img.maxFreqHz, 150);
  });

  test('gray is linear in dB', () async {
    // 60 dB below 0 dB: gray = round(255 * (1 - (dB + 60) / 60)).
    final img = (await buildSpectrogramImage(
      _data([
        [-60, -45, -30, -15],
        [0, -90, -12, -40],
      ]),
      dynamicRangeDb: 60,
      maxFreqHz: 5000,
    ))!;
    addTearDown(img.dispose);
    expect(await _gray(img.image), [
      [64, 170],
      [128, 51],
      [191, 255],
      [255, 0],
    ]);
  });

  test('digital silence is white, faint noise is not', () async {
    Future<Set<int>> grays(List<List<double>> db) async {
      final img = (await buildSpectrogramImage(
        _data(db),
        dynamicRangeDb: 70,
        maxFreqHz: 5000,
      ))!;
      addTearDown(img.dispose);
      return {for (final row in await _gray(img.image)) ...row};
    }

    // The core writes -200 dB for zeros.
    expect(await grays(List.filled(3, List.filled(4, -200))), {255});
    expect(
      await grays([
        [-200, -200],
        [-70, -200],
      ]),
      {0, 255},
    );
  });

  test('the range is relative to each image\'s own maximum', () async {
    Future<List<List<int>>> render(double offset) async {
      final img = (await buildSpectrogramImage(
        _data([
          [-60 + offset, -30 + offset],
          [offset, -20 + offset],
        ]),
        dynamicRangeDb: 60,
        maxFreqHz: 5000,
      ))!;
      addTearDown(img.dispose);
      return _gray(img.image);
    }

    expect(await render(0), await render(87.5));
  });

  test('a narrower dynamic range gives more white', () async {
    final img = (await buildSpectrogramImage(
      _data([
        [0, -10, -20, -40],
      ]),
      dynamicRangeDb: 20,
      maxFreqHz: 5000,
    ))!;
    addTearDown(img.dispose);
    // gray = round(255 * (1 - (dB + 20) / 20)); -40 dB is below the range.
    expect(await _gray(img.image), [
      [255],
      [255],
      [128],
      [0],
    ]);
  });

  test(
    'clearing the cache disposes its images and forces a recompute',
    () async {
      final cache = SpectrogramCache();
      var computes = 0;
      final made = <SpectrogramImage>[];
      Future<SpectrogramImage?> compute(SpectrogramRequest r) async {
        computes++;
        final img = (await buildSpectrogramImage(
          _data([
            [0, 0],
          ]),
          dynamicRangeDb: 70,
          maxFreqHz: 5000,
        ))!;
        made.add(img);
        return img;
      }

      final req = SpectrogramRequest(
        t0: 0,
        t1: 1,
        timeStepS: 0.002,
        settingsKey: 1,
      );
      final first = Completer<void>();
      cache.request(req, compute, (_) => first.complete());
      await first.future;
      expect(cache.lookup(req), same(made.single));
      cache.clear();
      expect(made.single.image.debugDisposed, isTrue);
      expect(cache.lookup(req), isNull);
      final second = Completer<void>();
      cache.request(req, compute, (_) => second.complete());
      await second.future;
      expect(computes, 2);
      cache.clear();
    },
  );

  test('requests are equal exactly when every field matches', () {
    SpectrogramRequest r({
      double t0 = 0,
      double t1 = 1,
      double step = 0.002,
      int key = 7,
    }) => SpectrogramRequest(t0: t0, t1: t1, timeStepS: step, settingsKey: key);
    expect(r(), r());
    expect(r().hashCode, r().hashCode);
    expect(r(t0: 0.5), isNot(r()));
    expect(r(t1: 2), isNot(r()));
    expect(r(step: 0.004), isNot(r()));
    expect(r(key: 8), isNot(r()));
  });
}
