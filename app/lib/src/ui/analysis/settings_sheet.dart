import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../analysis/analysis_settings.dart';
import '../breakpoints.dart';
import '../numbers.dart';

/// Shows the settings of a recording in a bottom sheet or a dialog. Returns
/// the new ones, or null if dismissed.
Future<AnalysisSettings?> showAnalysisSettings(
  BuildContext context,
  AnalysisSettings current,
) {
  if (isExpanded(context)) {
    return showDialog<AnalysisSettings>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640),
          child: _SettingsForm(current: current),
        ),
      ),
    );
  }
  return showModalBottomSheet<AnalysisSettings>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: _typing(context) ? 1 : 0.8,
        builder: (context, scroll) =>
            _SettingsForm(current: current, scrollController: scroll),
      ),
    ),
  );
}

/// The keyboard takes about half of the screen.
bool _typing(BuildContext context) =>
    MediaQuery.viewInsetsOf(context).bottom > 0;

class _SettingsForm extends StatefulWidget {
  const _SettingsForm({required this.current, this.scrollController});

  final AnalysisSettings current;
  final ScrollController? scrollController;

  @override
  State<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<_SettingsForm> {
  late final _fields = {
    for (final MapEntry(:key, :value) in _shownValues(widget.current).entries)
      key: TextEditingController(text: _text(value)),
  };

  static Map<String, double> _shownValues(AnalysisSettings s) => {
    'window': s.spectrogramWindowS * 1000,
    'maxFreq': s.spectrogramMaxFreqHz,
    'dynRange': s.dynamicRangeDb,
    'preEmph': s.spectrogramPreEmphasisHz,
    'minStep': s.spectrogramMinTimeStepS * 1000,
    'pitchFloor': s.pitchFloorHz,
    'pitchCeil': s.pitchCeilingHz,
    'formantCeil': s.formantCeilingHz,
    'intMinPitch': s.intensityMinPitchHz,
    'trackStep': s.trackTimeStepS * 1000,
  };

  String _text(double v) => v == v.roundToDouble()
      ? '${v.round()}'
      : AppLocalizations.of(context)!.localized('$v');

  late int _maxFormants;
  late bool _bandwidthFilter;

  @override
  void initState() {
    super.initState();
    _maxFormants = widget.current.maxFormants;
    _bandwidthFilter = widget.current.formantBandwidthFilter;
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Allowed values, in the unit of each field.
  static const _ranges = <String, (double, double)>{
    'window': (1, 100),
    'maxFreq': (500, 22050),
    'dynRange': (20, 120),
    'preEmph': (0, 1000),
    'minStep': (0.5, 50),
    'pitchFloor': (30, 800),
    'pitchCeil': (60, 2000),
    'formantCeil': (3000, 11000),
    'intMinPitch': (30, 600),
    'trackStep': (1, 100),
  };

  final _errors = <String, String>{};
  final _places = {for (final key in _ranges.keys) key: GlobalKey()};

  double? _read(String key) =>
      double.tryParse(_fields[key]!.text.trim().replaceAll(',', '.'));

  /// A value out of range is reported and left as typed.
  bool _check() {
    final l10n = AppLocalizations.of(context)!;
    String shown(double v) =>
        v == v.roundToDouble() ? '${v.round()}' : l10n.localized('$v');
    _errors.clear();
    for (final MapEntry(:key, value: (low, high)) in _ranges.entries) {
      final v = _read(key);
      if (v == null || !v.isFinite) {
        _errors[key] = l10n.enterNumber;
      } else if (v < low || v > high) {
        _errors[key] = l10n.valueRange(shown(low), shown(high));
      }
    }
    if (_errors.isEmpty && _read('pitchCeil')! <= _read('pitchFloor')!) {
      _errors['pitchCeil'] = l10n.invalidPitchRange;
    }
    return _errors.isEmpty;
  }

  void _apply() {
    setState(_check);
    if (_errors.isEmpty) {
      Navigator.pop(context, _collect());
      return;
    }
    final at = _places[_errors.keys.first]?.currentContext;
    if (at != null) Scrollable.ensureVisible(at, alignment: 0.3);
  }

  void _fill(AnalysisSettings s) => setState(() {
    _errors.clear();
    for (final MapEntry(:key, :value) in _shownValues(s).entries) {
      _fields[key]!.text = _text(value);
    }
    _maxFormants = s.maxFormants;
    _bandwidthFilter = s.formantBandwidthFilter;
  });

  void _applyVoicePreset(double floor, double ceiling, double formantCeil) {
    setState(() {
      _fields['pitchFloor']!.text = '${floor.round()}';
      _fields['pitchCeil']!.text = '${ceiling.round()}';
      _fields['formantCeil']!.text = '${formantCeil.round()}';
    });
  }

  AnalysisSettings _collect() => widget.current.copyWith(
    spectrogramWindowS: _read('window')! / 1000,
    spectrogramMaxFreqHz: _read('maxFreq'),
    dynamicRangeDb: _read('dynRange'),
    spectrogramPreEmphasisHz: _read('preEmph'),
    spectrogramMinTimeStepS: _read('minStep')! / 1000,
    pitchFloorHz: _read('pitchFloor'),
    pitchCeilingHz: _read('pitchCeil'),
    maxFormants: _maxFormants,
    formantCeilingHz: _read('formantCeil'),
    formantBandwidthFilter: _bandwidthFilter,
    intensityMinPitchHz: _read('intMinPitch'),
    trackTimeStepS: _read('trackStep')! / 1000,
  );

  /// Grows with the text size, up to the width of the sheet.
  double _fieldWidth(BuildContext context) =>
      140 * math.max(1, MediaQuery.textScalerOf(context).scale(14) / 14);

  Widget _field(String key, String label, String unit) {
    return SizedBox(
      key: _places[key],
      width: _fieldWidth(context),
      child: TextField(
        controller: _fields[key],
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: label,
          suffixText: unit,
          isDense: true,
          errorText: _errors[key],
          errorMaxLines: 3,
        ),
      ),
    );
  }

  Widget _section(String title, List<Widget> children) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Wrap(spacing: 12, runSpacing: 12, children: children),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final typing = _typing(context);
    return Column(
      children: [
        Expanded(
          // Builds every field: any of them may have an error to show.
          child: SingleChildScrollView(
            controller: widget.scrollController,
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.analysisSettingsTooltip,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                // Pitch range and formant ceiling.
                Wrap(
                  spacing: 8,
                  children: [
                    ActionChip(
                      label: Text(l10n.presetAdultMale),
                      onPressed: () => _applyVoicePreset(75, 300, 5000),
                    ),
                    ActionChip(
                      label: Text(l10n.presetAdultFemale),
                      onPressed: () => _applyVoicePreset(100, 500, 5500),
                    ),
                    ActionChip(
                      label: Text(l10n.presetChild),
                      onPressed: () => _applyVoicePreset(150, 800, 5500),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _section(l10n.sheetSpectrogram, [
                  _field('window', l10n.windowLength, 'ms'),
                  _field('maxFreq', l10n.maxFrequency, 'Hz'),
                  _field('dynRange', l10n.dynamicRange, 'dB'),
                  _field('preEmph', l10n.preEmphasisFrom, 'Hz'),
                  _field('minStep', l10n.minTimeStep, 'ms'),
                ]),
                _section(l10n.sheetPitch, [
                  _field('pitchFloor', l10n.floor, 'Hz'),
                  _field('pitchCeil', l10n.ceiling, 'Hz'),
                ]),
                _section(l10n.sheetFormants, [
                  SizedBox(
                    width: _fieldWidth(context),
                    child: DropdownButtonFormField<int>(
                      key: ValueKey(_maxFormants),
                      initialValue: _maxFormants,
                      decoration: InputDecoration(
                        labelText: l10n.count,
                        isDense: true,
                      ),
                      items: [
                        for (var n = 3; n <= 6; n++)
                          DropdownMenuItem(value: n, child: Text('$n')),
                      ],
                      onChanged: (v) =>
                          setState(() => _maxFormants = v ?? _maxFormants),
                    ),
                  ),
                  _field('formantCeil', l10n.formantCeiling, 'Hz'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      l10n.formantBandwidthFilter(
                        '${kFormantFilterBandwidthHz.round()}',
                      ),
                    ),
                    subtitle: Text(l10n.formantBandwidthFilterHint),
                    value: _bandwidthFilter,
                    onChanged: (v) => setState(() => _bandwidthFilter = v),
                  ),
                ]),
                _section(l10n.sheetIntensity, [
                  _field('intMinPitch', l10n.minimumPitch, 'Hz'),
                ]),
                _section(l10n.sheetTracks, [
                  _field('trackStep', l10n.trackTimeStep, 'ms'),
                ]),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 12,
            vertical: typing ? 2 : 12,
          ),
          child: OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            children: [
              if (!typing)
                TextButton(
                  onPressed: () => _fill(const AnalysisSettings()),
                  child: Text(l10n.resetToDefaults),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(l10n.cancel),
              ),
              FilledButton(onPressed: _apply, child: Text(l10n.apply)),
            ],
          ),
        ),
      ],
    );
  }
}
