import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;

/// Bridge for `RustLib.initMock`. A test sets the handlers it needs; the others
/// fail as an unavailable native library does.
class FakeRustApi extends RustLibApi {
  String coreVersion = 'test-core';

  FutureOr<rust.Sound> Function(String path)? loadSound;
  FutureOr<rust.WavInfo> Function(String path)? wavInfo;
  FutureOr<rust.QualityData> Function(String path)? wavQuality;
  FutureOr<rust.TextGridData> Function(String path)? readTextGrid;
  FutureOr<void> Function(String path, rust.TextGridData data)? writeTextGrid;
  rust.PitchEditsData Function(String text)? parsePitchEdits;
  String Function(rust.PitchEditsData data)? formatPitchEdits;
  FutureOr<rust.F0TrackData> Function(String path)? f0Track;
  FutureOr<rust.IntensityTrackData> Function(String path)? intensityTrack;
  FutureOr<rust.FormantTrackData> Function(String path)? formantTrack;

  /// Used with a bandwidth limit; [formantTrack] when null.
  FutureOr<rust.FormantTrackData> Function(String path)? filteredFormantTrack;

  final calls = <String>[];

  void reset() {
    coreVersion = 'test-core';
    loadSound = null;
    wavInfo = null;
    wavQuality = null;
    readTextGrid = null;
    writeTextGrid = null;
    parsePitchEdits = null;
    formatPitchEdits = null;
    f0Track = null;
    intensityTrack = null;
    formantTrack = null;
    filteredFormantTrack = null;
    calls.clear();
  }

  static Never _missing(String name) =>
      throw StateError('$name is not available in this test');

  @override
  String crateApiCoreCoreVersion() => coreVersion;

  @override
  Future<rust.Sound> crateApiCoreSoundLoad({required String path}) async {
    calls.add('Sound.load $path');
    return (loadSound ?? _missing('Sound.load'))(path);
  }

  @override
  Future<rust.WavInfo> crateApiCoreWavInfo({required String path}) async {
    calls.add('wavInfo $path');
    return (wavInfo ?? _missing('wavInfo'))(path);
  }

  @override
  Future<rust.QualityData> crateApiCoreWavQuality({
    required String path,
  }) async => (wavQuality ?? _missing('wavQuality'))(path);

  @override
  Future<rust.TextGridData> crateApiCoreReadTextGrid({
    required String path,
  }) async {
    calls.add('readTextGrid $path');
    return (readTextGrid ?? _missing('readTextGrid'))(path);
  }

  @override
  Future<void> crateApiCoreWriteTextGrid({
    required String path,
    required rust.TextGridData data,
  }) async {
    calls.add('writeTextGrid $path');
    await (writeTextGrid ?? _missing('writeTextGrid'))(path, data);
  }

  @override
  String crateApiCorePitchEditsPath({required String wavPath}) =>
      p.setExtension(wavPath, '.pitchedits.csv');

  @override
  rust.PitchEditsData crateApiCoreParsePitchEdits({required String text}) =>
      (parsePitchEdits ?? _missing('parsePitchEdits'))(text);

  @override
  String crateApiCoreFormatPitchEdits({required rust.PitchEditsData data}) =>
      (formatPitchEdits ?? _missing('formatPitchEdits'))(data);

  @override
  Future<rust.F0TrackData> crateApiCoreF0Track({
    required String path,
    required double timeStepS,
    required double f0MinHz,
    required double f0MaxHz,
  }) async => (f0Track ?? _missing('f0Track'))(path);

  @override
  Future<rust.IntensityTrackData> crateApiCoreIntensityTrack({
    required String path,
    required double timeStepS,
    required double minPitchHz,
  }) async => (intensityTrack ?? _missing('intensityTrack'))(path);

  @override
  Future<rust.FormantTrackData> crateApiCoreFormantTrack({
    required String path,
    required double timeStepS,
    required int maxFormants,
    required double ceilingHz,
    double? maxBandwidthHz,
  }) async =>
      ((maxBandwidthHz == null ? null : filteredFormantTrack) ??
      formantTrack ??
      _missing('formantTrack'))(path);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Installs one [FakeRustApi] for a test file: the bridge can be initialized
/// once per isolate.
FakeRustApi installFakeRust() {
  final api = FakeRustApi();
  RustLib.initMock(api: api);
  return api;
}

/// Header of a 16-bit PCM WAV; anything else fails as in the native parser.
rust.WavInfo wavInfoFromHeader(String path) {
  final bytes = File(path).readAsBytesSync();
  String tag(int at) => String.fromCharCodes(bytes.sublist(at, at + 4));
  if (bytes.length < 44 || tag(0) != 'RIFF' || tag(8) != 'WAVE') {
    throw const FormatException('not a RIFF/WAVE file');
  }
  final data = ByteData.sublistView(bytes);
  final channels = data.getUint16(22, Endian.little);
  final rate = data.getUint32(24, Endian.little);
  final payload = data.getUint32(40, Endian.little);
  final frames = payload ~/ (2 * channels);
  return rust.WavInfo(
    sampleRate: rate,
    channels: channels,
    nSamples: BigInt.from(frames),
    durationS: frames / rate,
  );
}

/// 16-bit mono WAV of [frames] silent samples.
Uint8List silentWav({int sampleRate = 16000, int frames = 1600}) {
  final bytes = Uint8List(44 + frames * 2);
  final data = ByteData.sublistView(bytes);
  void text(int at, String s) => bytes.setRange(at, at + 4, s.codeUnits);
  text(0, 'RIFF');
  data.setUint32(4, bytes.length - 8, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, frames * 2, Endian.little);
  return bytes;
}

/// One interval tier per name, each with a single labelled interval.
rust.TextGridData textGrid(
  List<String> tierNames, {
  double xmax = 1,
  String label = 'a',
}) => rust.TextGridData(
  xmin: 0,
  xmax: xmax,
  tiers: [
    for (final name in tierNames)
      rust.TextGridTierData(
        isPoint: false,
        name: name,
        xmin: 0,
        xmax: xmax,
        xmins: Float64List.fromList([0]),
        xmaxs: Float64List.fromList([xmax]),
        texts: [label],
      ),
  ],
);

/// Records the parameters of track requests. Envelope requests can be held.
class FakeSound implements rust.Sound {
  FakeSound({this.duration = 1});

  double duration;
  bool disposed = false;
  final requests = <String>[];

  /// The next envelope requests wait for these, in order.
  final pendingEnvelopes = <Completer<rust.WaveformEnvelope>>[];
  final envelopeRequests = <({double t0, double t1, int buckets})>[];
  final spectrogramRequests = <({double t0, double t1, double step})>[];

  rust.F0CandidatesData candidates = rust.F0CandidatesData(
    timesS: Float64List.fromList([0.005, 0.015, 0.025]),
    f0Hz: Float64List.fromList([200, 200, 0]),
    candidatesHz: Float64List.fromList([200, 100, 200, 400, 0, 0]),
    maxCandidates: 2,
  );

  @override
  double durationS() => duration;

  @override
  int sampleRate() => 16000;

  @override
  int channels() => 1;

  @override
  void dispose() => disposed = true;

  @override
  bool get isDisposed => disposed;

  @override
  Future<rust.F0CandidatesData> f0Candidates({
    required double timeStepS,
    required double f0MinHz,
    required double f0MaxHz,
  }) async {
    requests.add('pitch $timeStepS $f0MinHz $f0MaxHz');
    return candidates;
  }

  @override
  Future<rust.IntensityTrackData> intensity({
    required double timeStepS,
    required double minPitchHz,
  }) async {
    requests.add('intensity $timeStepS $minPitchHz');
    return rust.IntensityTrackData(
      timesS: Float64List.fromList([0.005, 0.015, 0.025]),
      db: Float64List.fromList([60, double.negativeInfinity, -300]),
    );
  }

  @override
  Future<rust.FormantTrackData> formants({
    required double timeStepS,
    required int maxFormants,
    required double ceilingHz,
    double? maxBandwidthHz,
  }) async {
    requests.add('formants $timeStepS $maxFormants $ceilingHz $maxBandwidthHz');
    return rust.FormantTrackData(
      timesS: Float64List.fromList([0.005, 0.015, 0.025]),
      maxFormants: 3,
      formantsHz: Float64List.fromList([500, 1500, 2500, 0, 1400, 0, 0, 0, 0]),
      bandwidthsHz: Float64List(9),
    );
  }

  @override
  Future<rust.WaveformEnvelope> envelope({
    required double t0S,
    required double t1S,
    required int nBuckets,
  }) {
    envelopeRequests.add((t0: t0S, t1: t1S, buckets: nBuckets));
    if (pendingEnvelopes.isNotEmpty) {
      return pendingEnvelopes.removeAt(0).future;
    }
    return Future.value(
      rust.WaveformEnvelope(
        min: Float32List(nBuckets),
        max: Float32List(nBuckets),
      ),
    );
  }

  @override
  Future<rust.SpectrogramData> spectrogramRange({
    required double t0S,
    required double t1S,
    required double windowS,
    required double timeStepS,
    required double maxFreqHz,
    required double preEmphasisHz,
  }) async {
    spectrogramRequests.add((t0: t0S, t1: t1S, step: timeStepS));
    return rust.SpectrogramData(
      nFrames: 2,
      nBins: 2,
      firstTimeS: t0S,
      timeStepS: timeStepS,
      freqStepHz: maxFreqHz,
      valuesDb: Float32List.fromList([0, -10, -20, -30]),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
