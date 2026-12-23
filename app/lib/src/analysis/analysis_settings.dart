import 'dart:convert';

/// `formant::MAX_BANDWIDTH_HZ` in the Rust core.
const kFormantFilterBandwidthHz = 400.0;

/// Analysis parameters of a recording, with the defaults of the Rust core.
/// [dynamicRangeDb] only affects the display.
class AnalysisSettings {
  const AnalysisSettings({
    this.spectrogramWindowS = 0.005,
    this.spectrogramMinTimeStepS = 0.002,
    this.spectrogramMaxFreqHz = 5000,
    this.spectrogramPreEmphasisHz = 0,
    this.dynamicRangeDb = 70,
    this.pitchFloorHz = 75,
    this.pitchCeilingHz = 600,
    this.maxFormants = 5,
    this.formantCeilingHz = 5500,
    this.formantBandwidthFilter = false,
    this.intensityMinPitchHz = 100,
    this.trackTimeStepS = 0.01,
  });

  final double spectrogramWindowS;
  final double spectrogramMinTimeStepS;
  final double spectrogramMaxFreqHz;
  final double spectrogramPreEmphasisHz;
  final double dynamicRangeDb;
  final double pitchFloorHz;
  final double pitchCeilingHz;
  final int maxFormants;
  final double formantCeilingHz;
  final bool formantBandwidthFilter;
  final double intensityMinPitchHz;
  final double trackTimeStepS;

  /// Null when the filter is off.
  double? get formantMaxBandwidthHz =>
      formantBandwidthFilter ? kFormantFilterBandwidthHz : null;

  AnalysisSettings copyWith({
    double? spectrogramWindowS,
    double? spectrogramMinTimeStepS,
    double? spectrogramMaxFreqHz,
    double? spectrogramPreEmphasisHz,
    double? dynamicRangeDb,
    double? pitchFloorHz,
    double? pitchCeilingHz,
    int? maxFormants,
    double? formantCeilingHz,
    bool? formantBandwidthFilter,
    double? intensityMinPitchHz,
    double? trackTimeStepS,
  }) {
    return AnalysisSettings(
      spectrogramWindowS: spectrogramWindowS ?? this.spectrogramWindowS,
      spectrogramMinTimeStepS:
          spectrogramMinTimeStepS ?? this.spectrogramMinTimeStepS,
      spectrogramMaxFreqHz: spectrogramMaxFreqHz ?? this.spectrogramMaxFreqHz,
      spectrogramPreEmphasisHz:
          spectrogramPreEmphasisHz ?? this.spectrogramPreEmphasisHz,
      dynamicRangeDb: dynamicRangeDb ?? this.dynamicRangeDb,
      pitchFloorHz: pitchFloorHz ?? this.pitchFloorHz,
      pitchCeilingHz: pitchCeilingHz ?? this.pitchCeilingHz,
      maxFormants: maxFormants ?? this.maxFormants,
      formantCeilingHz: formantCeilingHz ?? this.formantCeilingHz,
      formantBandwidthFilter:
          formantBandwidthFilter ?? this.formantBandwidthFilter,
      intensityMinPitchHz: intensityMinPitchHz ?? this.intensityMinPitchHz,
      trackTimeStepS: trackTimeStepS ?? this.trackTimeStepS,
    );
  }

  /// Whether the change needs a new spectrogram image.
  bool spectrogramDiffers(AnalysisSettings other) =>
      spectrogramWindowS != other.spectrogramWindowS ||
      spectrogramMinTimeStepS != other.spectrogramMinTimeStepS ||
      spectrogramMaxFreqHz != other.spectrogramMaxFreqHz ||
      spectrogramPreEmphasisHz != other.spectrogramPreEmphasisHz ||
      dynamicRangeDb != other.dynamicRangeDb;

  bool pitchDiffers(AnalysisSettings other) =>
      pitchFloorHz != other.pitchFloorHz ||
      pitchCeilingHz != other.pitchCeilingHz ||
      trackTimeStepS != other.trackTimeStepS;

  bool formantsDiffer(AnalysisSettings other) =>
      maxFormants != other.maxFormants ||
      formantCeilingHz != other.formantCeilingHz ||
      formantBandwidthFilter != other.formantBandwidthFilter ||
      trackTimeStepS != other.trackTimeStepS;

  bool intensityDiffers(AnalysisSettings other) =>
      intensityMinPitchHz != other.intensityMinPitchHz ||
      trackTimeStepS != other.trackTimeStepS;

  Map<String, Object?> toMap() => {
    'spectrogramWindowS': spectrogramWindowS,
    'spectrogramMinTimeStepS': spectrogramMinTimeStepS,
    'spectrogramMaxFreqHz': spectrogramMaxFreqHz,
    'spectrogramPreEmphasisHz': spectrogramPreEmphasisHz,
    'dynamicRangeDb': dynamicRangeDb,
    'pitchFloorHz': pitchFloorHz,
    'pitchCeilingHz': pitchCeilingHz,
    'maxFormants': maxFormants,
    'formantCeilingHz': formantCeilingHz,
    'formantBandwidthFilter': formantBandwidthFilter,
    'intensityMinPitchHz': intensityMinPitchHz,
    'trackTimeStepS': trackTimeStepS,
  };

  String toJson() => jsonEncode(toMap());

  /// Throws on values out of range or not finite.
  void validate() {
    void range(String name, double value, double low, double high) {
      if (!value.isFinite || value < low || value > high) {
        throw FormatException('$name must be between $low and $high');
      }
    }

    range('Spectrogram window', spectrogramWindowS, 0.001, 0.1);
    range('Spectrogram time step', spectrogramMinTimeStepS, 0.0005, 0.05);
    range('Spectrogram maximum frequency', spectrogramMaxFreqHz, 500, 22050);
    range('Spectrogram pre-emphasis', spectrogramPreEmphasisHz, 0, 1000);
    range('Dynamic range', dynamicRangeDb, 20, 120);
    range('Pitch floor', pitchFloorHz, 30, 800);
    range('Pitch ceiling', pitchCeilingHz, 60, 2000);
    if (pitchCeilingHz <= pitchFloorHz) {
      throw const FormatException(
        'Pitch ceiling must be greater than pitch floor',
      );
    }
    if (maxFormants < 3 || maxFormants > 6) {
      throw const FormatException('Formant count must be between 3 and 6');
    }
    range('Formant ceiling', formantCeilingHz, 3000, 11000);
    range('Intensity minimum pitch', intensityMinPitchHz, 30, 600);
    range('Track time step', trackTimeStepS, 0.001, 0.1);
  }

  /// Unknown fields are ignored; missing ones take their defaults.
  factory AnalysisSettings.fromJson(String json, {bool strict = false}) {
    Map<String, Object?> map;
    try {
      map = (jsonDecode(json) as Map).cast<String, Object?>();
    } catch (_) {
      if (strict) throw const FormatException('Invalid analysis settings JSON');
      return const AnalysisSettings();
    }
    const d = AnalysisSettings();
    double dbl(String key, double fallback) {
      final v = map[key];
      if (strict && map.containsKey(key) && v is! num) {
        throw FormatException('Invalid analysis setting: $key');
      }
      return v is num ? v.toDouble() : fallback;
    }

    final formants = map['maxFormants'];
    if (map.containsKey('maxFormants') &&
        (formants is! num ||
            !formants.isFinite ||
            formants != formants.roundToDouble())) {
      if (strict) {
        throw const FormatException('Formant count must be an integer');
      }
      return const AnalysisSettings();
    }
    final filter = map['formantBandwidthFilter'];
    if (strict &&
        map.containsKey('formantBandwidthFilter') &&
        filter is! bool) {
      throw const FormatException(
        'Invalid analysis setting: formantBandwidthFilter',
      );
    }
    final result = AnalysisSettings(
      spectrogramWindowS: dbl('spectrogramWindowS', d.spectrogramWindowS),
      spectrogramMinTimeStepS: dbl(
        'spectrogramMinTimeStepS',
        d.spectrogramMinTimeStepS,
      ),
      spectrogramMaxFreqHz: dbl('spectrogramMaxFreqHz', d.spectrogramMaxFreqHz),
      spectrogramPreEmphasisHz: dbl(
        'spectrogramPreEmphasisHz',
        d.spectrogramPreEmphasisHz,
      ),
      dynamicRangeDb: dbl('dynamicRangeDb', d.dynamicRangeDb),
      pitchFloorHz: dbl('pitchFloorHz', d.pitchFloorHz),
      pitchCeilingHz: dbl('pitchCeilingHz', d.pitchCeilingHz),
      maxFormants: formants is num ? formants.toInt() : d.maxFormants,
      formantCeilingHz: dbl('formantCeilingHz', d.formantCeilingHz),
      formantBandwidthFilter: filter is bool
          ? filter
          : d.formantBandwidthFilter,
      intensityMinPitchHz: dbl('intensityMinPitchHz', d.intensityMinPitchHz),
      trackTimeStepS: dbl('trackTimeStepS', d.trackTimeStepS),
    );
    try {
      result.validate();
    } on FormatException {
      if (strict) rethrow;
      return const AnalysisSettings();
    }
    return result;
  }

  @override
  bool operator ==(Object other) =>
      other is AnalysisSettings &&
      !spectrogramDiffers(other) &&
      !pitchDiffers(other) &&
      !formantsDiffer(other) &&
      !intensityDiffers(other);

  @override
  int get hashCode => Object.hashAll(toMap().values);
}
