import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../data/database.dart';
import '../version.dart';
import 'analysis_settings.dart';

// FormantParams::default() in core/src/formant.rs.
const _formantWindowS = 0.025;
const _formantPreEmphasisHz = 50.0;

Map<String, Object?> _effectiveFormantAnalysis(AnalysisSettings settings) => {
  'method': 'burg_lpc',
  'algorithm_revision': 5,
  'parameters': {
    'time_step_s': settings.trackTimeStepS,
    'max_formants': settings.maxFormants,
    'ceiling_hz': settings.formantCeilingHz,
    'window_s': _formantWindowS,
    'pre_emphasis_hz': _formantPreEmphasisHz,
    'bandwidth_filter': settings.formantBandwidthFilter,
    'max_bandwidth_hz': settings.formantMaxBandwidthHz,
  },
  'working_sample_rate_hz': 2.0 * settings.formantCeilingHz,
  'physical_window_s': 2.0 * _formantWindowS,
  'lpc_order': 2 * settings.maxFormants,
  'input_preprocessing': {
    'dc_removal': 'subtract_signal_mean_before_resampling',
    'centering_arithmetic': 'subtract_first_sample_then_subtract_residual_mean',
  },
  'resampling': {
    'method': 'windowed_sinc',
    'rate_ratio': 'working_sample_rate_hz / input_sample_rate_hz',
    'downsampling': {
      'window': 'kaiser',
      'minus_6_db_frequency': 'output_nyquist',
      'transition_width_hz': 200.0,
      'stopband_attenuation_db': 60.0,
      'kaiser_beta': '0.1102 * (60 - 8.7)',
      'half_width_input_samples':
          'ceil(((60 - 8) / (2.285 * 2 * pi * 200 / input_sample_rate_hz) + 1) / 2)',
      'cutoff_relative_to_input_nyquist': 'rate_ratio',
    },
    'upsampling': {
      'window': 'hann',
      'half_width_input_samples': 32,
      'cutoff_relative_to_input_nyquist': 0.95,
    },
    'kernel_normalization': 'unit_sum_full_kernel_per_output_phase',
    'interior_accumulation': 'local_anchor_plus_weighted_sample_differences',
    'boundary_accumulation': 'weighted_samples_with_zero_extension',
    'boundary_extension': 'zero',
    'equal_sample_rates': 'bypass',
  },
  'frame_preprocessing': {
    'dc_removal': 'subtract_frame_mean_before_gaussian_window',
    'centering_arithmetic': 'subtract_first_sample_then_subtract_residual_mean',
    'window': 'gaussian',
  },
  'root_solver': {
    'method': 'durand_kerner',
    'maximum_iterations': 200,
    'relative_step_tolerance': 1e-12,
    'relative_residual_tolerance': '64 * lpc_order * f64_epsilon',
    'relative_conjugate_tolerance': 8e-12,
    'coefficient_backward_error_tolerance':
        '64 * lpc_order * lpc_order * f64_epsilon',
    'validation':
        'Finite converged complete root set, residuals, unique conjugate pairs, '
        'and polynomial coefficient reconstruction.',
    'failure_policy': 'Reject the complete root set; every formant is missing.',
    'accuracy_limit':
        'Numerical acceptance does not bound individual root error.',
  },
  'candidate_selection': {
    'frequency_lower_bound_hz': 50.0,
    'frequency_upper_margin_hz': 50.0,
    'frequency_bounds': 'exclusive',
    'bandwidth_upper_bound': settings.formantBandwidthFilter
        ? 'inclusive'
        : 'none',
    'outside_unit_circle_roots':
        'reflect_to_reciprocal_magnitude_preserving_angle',
    'bandwidth_definition':
        'working_sample_rate_hz / pi * abs(ln(root_magnitude))',
    'slot_assignment': settings.formantBandwidthFilter
        ? 'ascending_frequency_after_filtering'
        : 'ascending_frequency_within_bounds',
    'removed_candidates': settings.formantBandwidthFilter
        ? 'Removed before numbering; higher survivors shift down.'
        : 'Only those outside the frequency bounds, before numbering.',
    'missing_slots': 'Trailing slots after the last surviving candidate.',
  },
};

/// Settings of a recording. Throws when the stored ones are corrupt.
AnalysisSettings settingsForRecording(
  Recording recording,
  AnalysisSettings fallback,
) {
  final stored = recording.analysisSettingsJson;
  final settings = stored == null
      ? fallback
      : AnalysisSettings.fromJson(stored, strict: true);
  settings.validate();
  return settings;
}

/// Metadata of a measured or excluded recording, with any error in its files.
Future<Map<String, Object?>> recordingMeasurementProvenance({
  required Recording recording,
  required String wavPath,
  required AnalysisSettings settings,
  String? textGridPath,
  String? pitchEditsPath,
  required String status,
  String? detail,
  int? rows,
}) async => {
  'recording_id': recording.id,
  'file': recording.relativePath,
  'display_name': recording.name,
  'status': status,
  'detail': ?detail,
  'rows': ?rows,
  'settings_origin': recording.analysisSettingsJson == null
      ? 'application_defaults'
      : 'recording',
  'analysis_settings': settings.toMap(),
  'formant_analysis': _effectiveFormantAnalysis(settings),
  'sources': {
    'wav': await _sourceIdentity(wavPath),
    if (textGridPath != null) 'textgrid': await _sourceIdentity(textGridPath),
    if (pitchEditsPath != null)
      'pitch_edits': await _sourceIdentity(pitchEditsPath),
  },
};

Future<Map<String, Object?>> _sourceIdentity(String path) async {
  final identity = <String, Object?>{'file': p.basename(path)};
  try {
    final digest = await sha256.bind(File(path).openRead()).single;
    identity['sha256'] = digest.toString();
  } catch (error) {
    identity['error'] = error.toString();
  }
  return identity;
}

/// Goes with the CSV, where an empty cell can mean unvoiced or no frames.
String measurementsMetadataJson({
  required String softwareVersion,
  required String tierName,
  required List<Map<String, Object?>> recordings,
}) => const JsonEncoder.withIndent('  ').convert({
  'schema_version': 2,
  'software': {
    'name': 'openphon',
    'version': softwareVersion,
    'version_source': 'bundled_pubspec',
  },
  'tier': tierName,
  'recipe': {
    'revision': 2,
    'interval_bounds': '[tmin_s, tmax_s)',
    'f0_summary': 'Finite positive F0 samples within the interval.',
    'median': 'Mean of the two middle samples when their count is even.',
    'formants': 'Nearest frame to the midpoint within the interval.',
    'intensity': 'Arithmetic mean of finite intensity samples in dB.',
    'missing_values': 'Empty CSV cells.',
    'coverage_columns': {
      'f0_frames': 'Finite F0 samples, including unvoiced zero samples.',
      'voiced_f0_frames': 'Finite positive F0 samples.',
      'intensity_frames': 'Finite intensity samples.',
    },
  },
  'recordings': recordings,
});

/// Release and build number of the bundled pubspec.yaml, as in 0.1.0-rc.6+6.
/// Overrides such as `--build-number` are not seen here.
Future<String> loadAppVersion({AssetBundle? bundle}) async {
  final manifest = await (bundle ?? rootBundle).loadString('pubspec.yaml');
  final match = RegExp(
    r'^version:\s*["\x27]?[\d.]+(\+\w+)?',
    multiLine: true,
  ).firstMatch(manifest);
  if (match == null) {
    throw const FormatException('Bundled pubspec.yaml has no version.');
  }
  return '$releaseVersion${match[1] ?? ''}';
}
