import 'dart:ui' show Color;

/// Display preferences of the analysis view: visible layers, colors, mark
/// size. Hidden tracks are still computed for the readout.
class ViewPrefs {
  const ViewPrefs({
    this.showSpectrogram = true,
    this.showPitch = true,
    this.showFormants = true,
    this.showIntensity = true,
    this.pitchColor = defaultPitchColor,
    this.formantColor = perFormant,
    this.intensityColor = defaultIntensityColor,
    this.markScale = 1.0,
  });

  /// Classic colors.
  static const int defaultPitchColor = 0xFF1565C0;
  static const int classicRed = 0xFFC62828;
  static const int defaultIntensityColor = 0xFF9E9D24;

  /// Value of [formantColor] that gives each formant its own color.
  static const int perFormant = 0;

  /// Distinct from both sets of colors, also for color-blind readers.
  static const _sixthFormant = Color(0xFFD500F9);

  static const _classicFormants = [
    Color(classicRed),
    Color(0xFFEF6C00),
    Color(0xFF7B1FA2),
    Color(0xFF00796B),
    Color(0xFF5D4037),
    _sixthFormant,
  ];

  /// Okabe-Ito colors without those of pitch and intensity.
  static const _okabeFormants = [
    Color(okabeVermillion),
    Color(0xFFCC79A7),
    Color(0xFF009E73),
    Color(0xFF56B4E9),
    Color(0xFF000000),
    _sixthFormant,
  ];

  /// Okabe-Ito colors of the presets.
  static const int okabeBlue = 0xFF0072B2;
  static const int okabeVermillion = 0xFFD55E00;
  static const int okabeOrange = 0xFFE69F00;

  /// Colors offered for each track in settings.
  static const List<int> swatches = [
    defaultPitchColor,
    classicRed,
    defaultIntensityColor,
    okabeBlue,
    okabeVermillion,
    okabeOrange,
    0xFF009E73, // Okabe-Ito bluish green
    0xFFCC79A7, // Okabe-Ito reddish purple
  ];

  /// The presets leave the visibility flags as they are.
  ViewPrefs withClassicPreset() => copyWith(
    pitchColor: defaultPitchColor,
    formantColor: perFormant,
    intensityColor: defaultIntensityColor,
    markScale: 1.0,
  );

  ViewPrefs withOkabeItoPreset() => copyWith(
    pitchColor: okabeBlue,
    formantColor: perFormant,
    intensityColor: okabeOrange,
    markScale: 1.0,
  );

  ViewPrefs withHighVisibilityPreset() =>
      withOkabeItoPreset().copyWith(markScale: 1.5);

  final bool showSpectrogram;
  final bool showPitch;
  final bool showFormants;
  final bool showIntensity;

  /// ARGB, as in the JSON.
  final int pitchColor;
  final int formantColor;
  final int intensityColor;

  /// Multiplies stroke widths and dot radii.
  final double markScale;

  Color get pitch => Color(pitchColor);

  /// Colors of F1, F2, ...; a single one if the user chose it.
  List<Color> get formants => formantColor != perFormant
      ? [Color(formantColor)]
      : pitchColor == okabeBlue
      ? _okabeFormants
      : _classicFormants;
  Color get intensity => Color(intensityColor);

  ViewPrefs copyWith({
    bool? showSpectrogram,
    bool? showPitch,
    bool? showFormants,
    bool? showIntensity,
    int? pitchColor,
    int? formantColor,
    int? intensityColor,
    double? markScale,
  }) {
    return ViewPrefs(
      showSpectrogram: showSpectrogram ?? this.showSpectrogram,
      showPitch: showPitch ?? this.showPitch,
      showFormants: showFormants ?? this.showFormants,
      showIntensity: showIntensity ?? this.showIntensity,
      pitchColor: pitchColor ?? this.pitchColor,
      formantColor: formantColor ?? this.formantColor,
      intensityColor: intensityColor ?? this.intensityColor,
      markScale: markScale ?? this.markScale,
    );
  }

  Map<String, Object> toMap() => {
    'showSpectrogram': showSpectrogram,
    'showPitch': showPitch,
    'showFormants': showFormants,
    'showIntensity': showIntensity,
    'pitchColor': pitchColor,
    'formantColor': formantColor,
    'formantColorChosen': formantColor != perFormant,
    'intensityColor': intensityColor,
    'markScale': markScale,
  };

  /// Unreadable values take their defaults.
  factory ViewPrefs.fromMap(Map<String, dynamic> map) {
    bool b(String key, bool fallback) =>
        map[key] is bool ? map[key] as bool : fallback;
    int i(String key, int fallback) =>
        map[key] is int ? map[key] as int : fallback;
    const d = ViewPrefs();
    final scale = map['markScale'];
    // Older files hold one color for all formants, picked or not.
    final formant = i('formantColor', d.formantColor);
    final oldPreset =
        !map.containsKey('formantColorChosen') &&
        (formant == classicRed || formant == okabeVermillion);
    return ViewPrefs(
      showSpectrogram: b('showSpectrogram', d.showSpectrogram),
      showPitch: b('showPitch', d.showPitch),
      showFormants: b('showFormants', d.showFormants),
      showIntensity: b('showIntensity', d.showIntensity),
      pitchColor: i('pitchColor', d.pitchColor),
      formantColor: oldPreset ? perFormant : formant,
      intensityColor: i('intensityColor', d.intensityColor),
      markScale: scale is num ? scale.toDouble().clamp(0.5, 3.0) : d.markScale,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ViewPrefs &&
      other.showSpectrogram == showSpectrogram &&
      other.showPitch == showPitch &&
      other.showFormants == showFormants &&
      other.showIntensity == showIntensity &&
      other.pitchColor == pitchColor &&
      other.formantColor == formantColor &&
      other.intensityColor == intensityColor &&
      other.markScale == markScale;

  @override
  int get hashCode => Object.hash(
    showSpectrogram,
    showPitch,
    showFormants,
    showIntensity,
    pitchColor,
    formantColor,
    intensityColor,
    markScale,
  );
}
