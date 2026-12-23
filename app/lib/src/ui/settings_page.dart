import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';

import '../analysis/analysis_settings.dart';
import '../analysis/view_prefs.dart';
import '../audio/recorder_service.dart' show RecordingOptions;
import '../data/app_prefs.dart';
import '../rust/api/core.dart' as rust_core;
import '../version.dart';
import 'analysis/settings_sheet.dart';
import 'numbers.dart';

/// App settings: appearance, analysis defaults, about.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.prefs});

  final AppPrefs prefs;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: ListenableBuilder(
        listenable: prefs,
        builder: (context, _) => ListView(
          children: [
            _SectionHeader(l10n.appearance),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _Segments(
                options: [
                  (
                    ThemeMode.system,
                    l10n.themeSystem,
                    const Icon(Icons.brightness_auto),
                  ),
                  (
                    ThemeMode.light,
                    l10n.themeLight,
                    const Icon(Icons.light_mode),
                  ),
                  (ThemeMode.dark, l10n.themeDark, const Icon(Icons.dark_mode)),
                ],
                selected: prefs.themeMode,
                onSelected: prefs.setThemeMode,
              ),
            ),
            const SizedBox(height: 8),
            _SectionHeader(l10n.language),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _Segments(
                options: [
                  ('', l10n.themeSystem, null),
                  // Each language is named in its own.
                  ('en', 'English', null),
                  ('es', 'Español', null),
                ],
                selected: prefs.language ?? '',
                onSelected: (s) => prefs.setLanguage(s.isEmpty ? null : s),
              ),
            ),
            const SizedBox(height: 8),
            _SectionHeader(l10n.analysisSection),
            ListTile(
              leading: const Icon(Icons.tune),
              title: Text(l10n.defaultAnalysisSettings),
              subtitle: Text(
                prefs.defaultAnalysisSettings == null
                    ? l10n.usingBuiltInDefaults
                    : l10n.customizedDefaults,
              ),
              onTap: () async {
                final next = await showAnalysisSettings(
                  context,
                  prefs.defaultAnalysisSettings ?? const AnalysisSettings(),
                );
                if (next != null) await prefs.setDefaultAnalysisSettings(next);
              },
            ),
            if (prefs.defaultAnalysisSettings != null)
              ListTile(
                leading: const Icon(Icons.restart_alt),
                title: Text(l10n.resetAnalysisDefaults),
                onTap: () => prefs.setDefaultAnalysisSettings(null),
              ),
            const SizedBox(height: 8),
            _SectionHeader(l10n.recordingSection),
            ListTile(
              leading: const Icon(Icons.speed),
              // Stacked when the text is large.
              title: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                children: [
                  Text(l10n.recordingSampleRate),
                  DropdownButton<int>(
                    value: prefs.recordingOptions.sampleRate,
                    itemHeight: null,
                    items: [
                      for (final rate in RecordingOptions.allowedSampleRates)
                        DropdownMenuItem(value: rate, child: Text('$rate Hz')),
                    ],
                    onChanged: (v) => prefs.setRecordingOptions(
                      prefs.recordingOptions.copyWith(sampleRate: v),
                    ),
                  ),
                ],
              ),
            ),
            // The iOS recorder applies them only to streams.
            if (defaultTargetPlatform != TargetPlatform.iOS) ...[
              SwitchListTile(
                secondary: const Icon(Icons.auto_fix_high),
                title: Text(l10n.autoGain),
                subtitle: Text(l10n.recordingDspHint),
                value: prefs.recordingOptions.autoGain,
                onChanged: (v) => prefs.setRecordingOptions(
                  prefs.recordingOptions.copyWith(autoGain: v),
                ),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.hearing_disabled),
                title: Text(l10n.echoCancel),
                subtitle: Text(l10n.recordingDspHint),
                value: prefs.recordingOptions.echoCancel,
                onChanged: (v) => prefs.setRecordingOptions(
                  prefs.recordingOptions.copyWith(echoCancel: v),
                ),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.noise_aware),
                title: Text(l10n.noiseSuppress),
                subtitle: Text(l10n.recordingDspHint),
                value: prefs.recordingOptions.noiseSuppress,
                onChanged: (v) => prefs.setRecordingOptions(
                  prefs.recordingOptions.copyWith(noiseSuppress: v),
                ),
              ),
            ],
            const SizedBox(height: 8),
            _SectionHeader(l10n.sheetTracks),
            _TrackAppearance(prefs: prefs),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.memory),
              title: Text(l10n.coreVersion(rust_core.coreVersion())),
              dense: true,
            ),
            AboutListTile(
              icon: const Icon(Icons.info_outline),
              applicationName: l10n.appTitle,
              applicationVersion: l10n.aboutVersion(releaseVersion),
              applicationLegalese: l10n.aboutLegalese,
              child: Text(l10n.aboutOpenphon),
            ),
          ],
        ),
      ),
    );
  }
}

/// Presets, colors and size of the track marks.
class _TrackAppearance extends StatelessWidget {
  const _TrackAppearance({required this.prefs});

  final AppPrefs prefs;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final vp = prefs.viewPrefs;
    final String? preset;
    if (vp == vp.withClassicPreset()) {
      preset = 'classic';
    } else if (vp == vp.withOkabeItoPreset()) {
      preset = 'okabe';
    } else if (vp == vp.withHighVisibilityPreset()) {
      preset = 'highvis';
    } else {
      preset = null;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Segments(
            options: [
              ('classic', l10n.presetClassic, null),
              ('okabe', l10n.presetOkabeIto, null),
              ('highvis', l10n.presetHighVisibility, null),
            ],
            selected: preset,
            onSelected: (s) => prefs.setViewPrefs(switch (s) {
              'classic' => vp.withClassicPreset(),
              'okabe' => vp.withOkabeItoPreset(),
              _ => vp.withHighVisibilityPreset(),
            }),
          ),
          const SizedBox(height: 12),
          _swatchRow(
            context,
            l10n.sheetPitch,
            vp.pitchColor,
            (c) => prefs.setViewPrefs(vp.copyWith(pitchColor: c)),
          ),
          _swatchRow(
            context,
            l10n.sheetFormants,
            vp.formantColor,
            (c) => prefs.setViewPrefs(vp.copyWith(formantColor: c)),
            perItem: vp.copyWith(formantColor: ViewPrefs.perFormant).formants,
          ),
          _swatchRow(
            context,
            l10n.sheetIntensity,
            vp.intensityColor,
            (c) => prefs.setViewPrefs(vp.copyWith(intensityColor: c)),
          ),
          const SizedBox(height: 4),
          ExcludeSemantics(child: Text(l10n.markSize)),
          _markScale(l10n, vp),
        ],
      ),
    );
  }

  /// Described here: the slider's value label is in an overlay, and when it
  /// scrolls iOS loses the accessibility tree of the whole app.
  Widget _markScale(AppLocalizations l10n, ViewPrefs vp) {
    const min = 0.75, max = 2.0, step = 0.25;
    final now = vp.markScale.clamp(min, max);
    String text(double v) => '${l10n.localized('$v')}×';
    void set(double v) => prefs.setViewPrefs(vp.copyWith(markScale: v));
    final more = now < max ? math.min(now + step, max) : null;
    final less = now > min ? math.max(now - step, min) : null;
    return Semantics(
      container: true,
      slider: true,
      label: l10n.markSize,
      value: text(now),
      increasedValue: more == null ? null : text(more),
      decreasedValue: less == null ? null : text(less),
      onIncrease: more == null ? null : () => set(more),
      onDecrease: less == null ? null : () => set(less),
      child: ExcludeSemantics(
        child: Slider(
          value: now,
          min: min,
          max: max,
          divisions: (max - min) ~/ step,
          label: text(vp.markScale),
          onChanged: set,
        ),
      ),
    );
  }

  Widget _swatchRow(
    BuildContext context,
    String label,
    int current,
    void Function(int) onPick, {
    List<Color>? perItem,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    Widget swatch(int value, String semantics, {Color? color, Gradient? mix}) =>
        Semantics(
          label: semantics,
          button: true,
          selected: value == current,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => onPick(value),
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: color,
                gradient: mix,
                shape: BoxShape.circle,
                border: value == current
                    ? Border.all(width: 3, color: scheme.onSurface)
                    : Border.all(color: scheme.outlineVariant),
              ),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 80 * MediaQuery.textScalerOf(context).scale(14) / 14,
            child: Text(label),
          ),
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (perItem != null)
                  swatch(
                    ViewPrefs.perFormant,
                    l10n.oneColorPerFormant,
                    // One sector for each formant.
                    mix: SweepGradient(
                      colors: [
                        for (final c in perItem) ...[c, c],
                      ],
                      stops: [
                        for (var k = 0; k < perItem.length; k++) ...[
                          k / perItem.length,
                          (k + 1) / perItem.length,
                        ],
                      ],
                    ),
                  ),
                for (final argb in ViewPrefs.swatches)
                  swatch(
                    argb,
                    l10n.colorOptionSemantics(label, _colorName(argb, l10n)),
                    color: Color(argb),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Names of [ViewPrefs.swatches], for screen readers.
String _colorName(int argb, AppLocalizations l10n) => switch (argb) {
  ViewPrefs.defaultPitchColor => l10n.colorDarkBlue,
  ViewPrefs.classicRed => l10n.colorRed,
  ViewPrefs.defaultIntensityColor => l10n.colorOlive,
  ViewPrefs.okabeBlue => l10n.colorBlue,
  ViewPrefs.okabeVermillion => l10n.colorVermillion,
  ViewPrefs.okabeOrange => l10n.colorOrange,
  0xFF009E73 => l10n.colorGreen,
  0xFFCC79A7 => l10n.colorPink,
  _ => '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
};

/// One choice among [options], stacked when a name would be broken.
class _Segments<T extends Object> extends StatelessWidget {
  const _Segments({
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  final List<(T, String, Widget?)> options;
  final T? selected;
  final void Function(T) onSelected;

  /// Margins of a segment, with its icon and gap.
  static const _margins = 28.0;
  static const _mark = 18.0 + 8;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      var widest = 0.0;
      for (final word in options.expand((o) => o.$2.split(' '))) {
        final text = TextPainter(
          text: TextSpan(
            text: word,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
        )..layout();
        if (text.width > widest) widest = text.width;
        text.dispose();
      }
      final room = constraints.maxWidth / options.length - widest - _margins;
      final marked = room >= _mark;
      final fits = marked || room >= 0 && options.every((o) => o.$3 == null);
      return SizedBox(
        width: fits ? null : constraints.maxWidth,
        child: SegmentedButton<T>(
          direction: fits ? Axis.horizontal : Axis.vertical,
          showSelectedIcon: marked || !fits,
          // Round ends would cut the first and last names.
          style: fits
              ? null
              : const ButtonStyle(
                  shape: WidgetStatePropertyAll(
                    RoundedRectangleBorder(
                      borderRadius: BorderRadius.all(Radius.circular(16)),
                    ),
                  ),
                ),
          emptySelectionAllowed: selected == null,
          segments: [
            for (final (value, name, icon) in options)
              ButtonSegment(value: value, label: Text(name), icon: icon),
          ],
          selected: {?selected},
          onSelectionChanged: (s) => onSelected(s.first),
        ),
      );
    },
  );
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
