import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/ui/analysis/readout_panel.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';

import 'analysis_harness.dart';

Widget _app(Locale locale, Widget body) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: body),
);

Future<TestController> _controller() async {
  final c = TestController(
    trackLoader: FakeTrackLoader(
      f0: candidates(times: frameTimes(3), f0: [200, 200, 200]),
    ),
  );
  await c.open();
  c.pitchEditMode = true;
  return c;
}

Widget _screen(TestController c) => Column(
  children: [
    ReadoutPanel(controller: c),
    TransportBar(controller: c, prefs: MemoryPrefs()),
  ],
);

void main() {
  test('every analysis-screen string resolves in every supported locale', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final l = lookupAppLocalizations(locale);
      final plain = <String>[
        l.play,
        l.pause,
        l.playSelection,
        l.loopSelectionTooltip,
        l.playbackRateTooltip,
        l.layersTooltip,
        l.zoomToSelection,
        l.zoomToFit,
        l.saveSelectionWavTooltip,
        l.insertBoundaryTooltip,
        l.deleteBoundaryTooltip,
        l.undoTooltip,
        l.redoTooltip,
        l.textGridMenu,
        l.editPitchTooltip,
        l.voiceReportTitle,
        l.analysisSettingsTooltip,
        l.clearSelection,
        l.tapSpectrogramHint,
        l.waveformSemantics,
        l.spectrogramSemantics,
        l.pitchEditHint,
        l.octaveDownTooltip,
        l.octaveUpTooltip,
        l.unvoiceTooltip,
        l.voiceTooltip,
        l.revertPitchTooltip,
        l.tabView,
        l.tabAnnotate,
        l.tabF0,
        l.tabMeasure,
        l.toolZoomIn,
        l.toolShowAll,
        l.toolBoundary,
        l.toolOctaveDown,
        l.toolOctaveUp,
        l.pitchEditHintZoom,
        l.annotateHint,
        l.exportNeedsTextGrid,
        l.keyEnter,
        l.keyDelete,
        l.toolUnvoiced,
        l.toolVoiced,
        l.toolRevert,
        l.toolReport,
        l.toolExport,
        l.toolSaveWav,
        l.discardPitchEdits,
        l.restorePitchSettings,
        l.almostSilentNotice,
        l.analysisPitchBlocked,
        l.sheetSpectrogram,
        l.sheetPitch,
        l.sheetFormants,
        l.sheetIntensity,
      ];
      for (final s in plain) {
        expect(s.trim(), isNotEmpty, reason: '$locale');
      }
      expect(l.selectionSpan('0.300'), contains('0.300'));
      expect(l.pitchEditedFrames(7), contains('7'));
      expect(l.analysisFailed('pitch: x'), contains('pitch: x'));
      expect(l.couldNotOpenRecording('boom'), contains('boom'));
      final other = l.pitchEditsOtherSettings('0.005', '100', '500');
      for (final v in ['0.005', '100', '500']) {
        expect(other, contains(v), reason: '$locale');
      }
      expect(
        l.tierStripSemantics('phones, tones', 'tones'),
        allOf(contains('phones, tones'), contains('tones')),
      );
    }
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('the analysis controls render in $locale', (tester) async {
      setWindowSize(tester, const Size(1200, 900));
      final c = await _controller();
      await tester.pumpWidget(_app(locale, _screen(c)));
      final l = lookupAppLocalizations(locale);
      expect(find.byTooltip(l.play), findsOneWidget);
      expect(find.byTooltip(l.octaveDownTooltip), findsOneWidget);
      expect(find.text(l.tapSpectrogramHint), findsOneWidget);
      expect(find.text(l.pitchEditHint), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an unsupported locale falls back to the first', (tester) async {
    setWindowSize(tester, const Size(1200, 900));
    final c = await _controller();
    c.setSelection(const TimeSelection(0.1, 0.4));
    await tester.pumpWidget(_app(const Locale('fr', 'FR'), _screen(c)));
    final context = tester.element(find.byType(TransportBar));
    final fallback = AppLocalizations.supportedLocales.first;
    expect(Localizations.localeOf(context).languageCode, fallback.languageCode);
    final l = lookupAppLocalizations(fallback);
    expect(find.byTooltip(l.play), findsOneWidget);
    expect(find.text(l.selectionSpan('0.300')), findsOneWidget);
  });
}
