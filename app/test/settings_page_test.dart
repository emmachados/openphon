import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/main.dart' show registerRustLicenses;
import 'package:openphon/src/analysis/view_prefs.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:openphon/src/ui/settings_page.dart';
import 'package:path/path.dart' as p;

import 'support/editor_screen.dart' show loadRoboto;
import 'support/fake_rust.dart';

void main() {
  late FakeRustApi rust;
  late Directory dir;
  late File file;
  late AppPrefs prefs;

  setUpAll(() async {
    rust = installFakeRust();
    await loadRoboto();
  });
  tearDownAll(RustLib.dispose);

  setUp(() async {
    rust.reset();
    dir = await Directory.systemTemp.createTemp('openphon_settings_page_');
    file = File(p.join(dir.path, 'prefs.json'));
    prefs = AppPrefs(fileOverride: file);
  });

  tearDown(() => dir.delete(recursive: true));

  Future<void> open(
    WidgetTester tester, {
    String language = 'en',
    double width = 800,
    double textScale = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, width < 800 ? 6000 : 2400);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale(language),
        home: SettingsPage(prefs: prefs),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Preferences as read from disk, once [check] holds.
  Future<AppPrefs> reloaded(
    WidgetTester tester,
    bool Function(AppPrefs) check,
  ) async {
    for (var i = 0; i < 100; i++) {
      final fresh = AppPrefs(fileOverride: file);
      await tester.runAsync(fresh.load);
      if (check(fresh)) return fresh;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    fail(
      'Preference never reached disk: ${await tester.runAsync(file.readAsString)}',
    );
  }

  testWidgets('every theme choice is stored and survives a reload', (
    tester,
  ) async {
    await open(tester);
    for (final (label, mode) in [
      ('Dark', ThemeMode.dark),
      ('Light', ThemeMode.light),
      ('System', ThemeMode.system),
    ]) {
      await tester.tap(
        find.descendant(
          of: find.byType(SegmentedButton<ThemeMode>),
          matching: find.text(label),
        ),
      );
      await tester.pumpAndSettle();
      expect(prefs.themeMode, mode);
      await reloaded(tester, (r) => r.themeMode == mode);
    }
  });

  testWidgets('custom analysis defaults are stored, labelled and reset', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('Using built-in defaults'), findsOneWidget);
    expect(find.text('Reset analysis defaults'), findsNothing);
    await tester.tap(find.text('Default analysis settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Child'));
    await tester.pump();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(prefs.defaultAnalysisSettings!.pitchFloorHz, 150);
    expect(prefs.defaultAnalysisSettings!.pitchCeilingHz, 800);
    expect(
      find.text('Customized; applied to recordings without their own'),
      findsOneWidget,
    );
    final stored = await reloaded(
      tester,
      (r) => r.defaultAnalysisSettings?.pitchFloorHz == 150,
    );
    expect(stored.defaultAnalysisSettings!.formantCeilingHz, 5500);

    await tester.tap(find.text('Reset analysis defaults'));
    await tester.pumpAndSettle();
    expect(prefs.defaultAnalysisSettings, isNull);
    expect(find.text('Using built-in defaults'), findsOneWidget);
    expect(find.text('Reset analysis defaults'), findsNothing);
    await reloaded(tester, (r) => r.defaultAnalysisSettings == null);
  });

  testWidgets('dismissing the defaults sheet changes nothing', (tester) async {
    await open(tester);
    await tester.tap(find.text('Default analysis settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Child'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(prefs.defaultAnalysisSettings, isNull);
    expect(find.text('Using built-in defaults'), findsOneWidget);
    expect(file.existsSync(), isFalse);
  });

  testWidgets('the sample rate menu offers the four documented rates', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('44100 Hz'), findsOneWidget);
    await tester.tap(find.text('44100 Hz'));
    await tester.pumpAndSettle();
    for (final rate in ['16000 Hz', '22050 Hz', '48000 Hz']) {
      expect(find.text(rate), findsWidgets);
    }
    await tester.tap(find.text('48000 Hz').last);
    await tester.pumpAndSettle();
    expect(prefs.recordingOptions.sampleRate, 48000);
    expect(find.text('48000 Hz'), findsOneWidget);
    await reloaded(tester, (r) => r.recordingOptions.sampleRate == 48000);
  });

  testWidgets('screen readers can set the size of marks', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    // iOS empties the tree when a node placed by an overlay scrolls.
    expect(
      find.semantics.byPredicate((n) => n.traversalParentIdentifier != null),
      findsNothing,
    );
    final slider = find.semantics.byPredicate(
      (n) => n.getSemanticsData().flagsCollection.isSlider,
    );
    void expectValue(String value) =>
        expect(slider, isSemantics(label: 'Mark size', value: value));
    expectValue('1.0×');
    tester.semantics.increase(slider);
    await tester.pumpAndSettle();
    expectValue('1.25×');
    expect(prefs.viewPrefs.markScale, 1.25);
    for (var i = 0; i < 2; i++) {
      tester.semantics.decrease(slider);
      await tester.pumpAndSettle();
    }
    expectValue('0.75×');
    expect(
      slider.evaluate().single.getSemanticsData().hasAction(
        SemanticsAction.decrease,
      ),
      isFalse,
    );
    semantics.dispose();
  });

  testWidgets('microphone DSP switches start off and each is stored', (
    tester,
  ) async {
    await open(tester);
    final titles = [
      'Automatic gain control',
      'Echo cancellation',
      'Noise suppression',
    ];
    for (final title in titles) {
      final tile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, title),
      );
      expect(tile.value, isFalse, reason: title);
    }
    expect(find.text('Leave off for acoustic measurement'), findsNWidgets(3));
    await tester.tap(find.text('Echo cancellation'));
    await tester.pumpAndSettle();
    expect(prefs.recordingOptions.echoCancel, isTrue);
    expect(prefs.recordingOptions.autoGain, isFalse);
    expect(prefs.recordingOptions.noiseSuppress, isFalse);
    await reloaded(tester, (r) => r.recordingOptions.echoCancel);
    await tester.tap(find.text('Automatic gain control'));
    await tester.pumpAndSettle();
    await reloaded(tester, (r) => r.recordingOptions.autoGain);
    await tester.tap(find.text('Noise suppression'));
    await tester.pumpAndSettle();
    final stored = await reloaded(
      tester,
      (r) =>
          r.recordingOptions.autoGain &&
          r.recordingOptions.echoCancel &&
          r.recordingOptions.noiseSuppress,
    );
    expect(stored.recordingOptions.sampleRate, 44100);
    await tester.tap(find.text('Echo cancellation'));
    await tester.pumpAndSettle();
    expect(prefs.recordingOptions.echoCancel, isFalse);
    await reloaded(tester, (r) => !r.recordingOptions.echoCancel);
  });

  testWidgets('switches the recorder ignores are not offered on iOS', (
    tester,
  ) async {
    await open(tester);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.text('44100 Hz'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('appearance presets set the documented palettes', (tester) async {
    await open(tester);
    SegmentedButton<String> presets() =>
        tester.widget(find.byType(SegmentedButton<String>).last);
    expect(presets().selected, {'classic'});
    await tester.tap(find.text('Okabe-Ito'));
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs.pitchColor, ViewPrefs.okabeBlue);
    expect(
      prefs.viewPrefs.formants.first,
      const Color(ViewPrefs.okabeVermillion),
    );
    expect(prefs.viewPrefs.intensityColor, ViewPrefs.okabeOrange);
    expect(prefs.viewPrefs.markScale, 1.0);
    expect(presets().selected, {'okabe'});
    await reloaded(
      tester,
      (r) => r.viewPrefs.pitchColor == ViewPrefs.okabeBlue,
    );
    await tester.tap(find.text('High visibility'));
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs.markScale, 1.5);
    expect(presets().selected, {'highvis'});
    await reloaded(tester, (r) => r.viewPrefs.markScale == 1.5);
    await tester.tap(find.text('Classic'));
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs, const ViewPrefs());
    await reloaded(tester, (r) => r.viewPrefs == const ViewPrefs());
  });

  testWidgets('a swatch recolours its own track and clears the preset', (
    tester,
  ) async {
    await open(tester);
    final pitchSwatches = find.bySemanticsLabel(
      RegExp('Color option for Pitch: '),
    );
    expect(pitchSwatches, findsNWidgets(ViewPrefs.swatches.length));
    expect(
      find.bySemanticsLabel(RegExp('Color option for Formants: ')),
      findsNWidgets(ViewPrefs.swatches.length),
    );
    // Okabe-Ito bluish green, in no preset.
    await tester.tap(pitchSwatches.at(6));
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs.pitchColor, ViewPrefs.swatches[6]);
    expect(prefs.viewPrefs.formantColor, ViewPrefs.perFormant);
    expect(
      tester
          .widget<SegmentedButton<String>>(
            find.byType(SegmentedButton<String>).last,
          )
          .selected,
      isEmpty,
    );
    await reloaded(
      tester,
      (r) => r.viewPrefs.pitchColor == ViewPrefs.swatches[6],
    );
    await tester.tap(find.bySemanticsLabel('Color option for Intensity: blue'));
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs.intensityColor, ViewPrefs.okabeBlue);
    await reloaded(
      tester,
      (r) => r.viewPrefs.intensityColor == ViewPrefs.okabeBlue,
    );
    await tester.tap(
      find.bySemanticsLabel(RegExp('Color option for Formants: ')).at(7),
    );
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs.formantColor, ViewPrefs.swatches[7]);
    await reloaded(
      tester,
      (r) =>
          r.viewPrefs.pitchColor == ViewPrefs.swatches[6] &&
          r.viewPrefs.intensityColor == ViewPrefs.okabeBlue &&
          r.viewPrefs.formantColor == ViewPrefs.swatches[7],
    );
  });

  testWidgets('a screen reader tells the colours apart', (tester) async {
    for (final language in ['en', 'es']) {
      await open(tester, language: language);
      final names = tester
          .widgetList<Semantics>(
            find.byWidgetPredicate(
              (w) =>
                  w is Semantics &&
                  (w.properties.label ?? '').startsWith(
                    RegExp('Color (option )?(for|para) '),
                  ),
            ),
          )
          .map((w) => w.properties.label!)
          .toList();
      expect(names, hasLength(3 * ViewPrefs.swatches.length));
      expect(names.toSet(), hasLength(names.length));
      expect(names.where((n) => n.contains('#')), isEmpty);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('button names fit a small screen', (tester) async {
    for (final language in ['en', 'es']) {
      for (final width in [320.0, 360.0, 411.0]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          await open(
            tester,
            language: language,
            width: width,
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
          final names = find.descendant(
            of: find.bySubtype<SegmentedButton<Object>>(),
            matching: find.byType(RichText),
          );
          expect(names, findsAtLeast(9));
          for (final text in tester.renderObjectList<RenderParagraph>(names)) {
            final words = text.text.toPlainText().split(' ');
            for (final word in words) {
              final painter = TextPainter(
                text: TextSpan(text: word, style: text.text.style),
                textScaler: text.textScaler,
                textDirection: TextDirection.ltr,
              )..layout();
              expect(
                painter.width,
                lessThanOrEqualTo(text.size.width + 0.5),
                reason: '$word, $language, $width dp, text at $scale',
              );
              painter.dispose();
            }
          }
          await tester.pumpWidget(const SizedBox());
        }
      }
    }
  });

  testWidgets('the sample rate fits the largest text size', (tester) async {
    await open(tester, language: 'es', width: 402, textScale: 3.1);
    final name = tester.getSize(find.text('Frecuencia de muestreo'));
    expect(name.width, greaterThan(200));
    expect(name.height, lessThan(3 * 16 * 1.5 * 3.1));
    final menu = tester.getRect(find.byType(DropdownButton<int>));
    final rate = tester.getRect(find.text('44100 Hz'));
    expect(menu.expandToInclude(rate), menu);
  });

  testWidgets('the mark size slider spans 0.75-2 in quarter steps', (
    tester,
  ) async {
    await open(tester);
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.min, 0.75);
    expect(slider.max, 2.0);
    expect(slider.divisions, 5);
    expect(slider.value, 1.0);
    final box = tester.getRect(find.byType(Slider));
    await tester.tapAt(Offset(box.right - 2, box.center.dy));
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs.markScale, 2.0);
    await reloaded(tester, (r) => r.viewPrefs.markScale == 2.0);
    await tester.tapAt(Offset(box.left + 2, box.center.dy));
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs.markScale, 0.75);
    await reloaded(tester, (r) => r.viewPrefs.markScale == 0.75);
  });

  testWidgets('the mark size is read with a comma in Spanish', (tester) async {
    await tester.runAsync(
      () => prefs.setViewPrefs(prefs.viewPrefs.copyWith(markScale: 1.25)),
    );
    await open(tester, language: 'es');
    expect(tester.widget<Slider>(find.byType(Slider)).label, '1,25×');
  });

  testWidgets('settings from a previous session are shown on open', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final earlier = AppPrefs(fileOverride: file);
      await earlier.setThemeMode(ThemeMode.dark);
      await earlier.setRecordingOptions(
        earlier.recordingOptions.copyWith(sampleRate: 16000, autoGain: true),
      );
      await earlier.setViewPrefs(const ViewPrefs().withOkabeItoPreset());
      await prefs.load();
    });
    await open(tester);
    expect(
      tester
          .widget<SegmentedButton<ThemeMode>>(
            find.byType(SegmentedButton<ThemeMode>),
          )
          .selected,
      {ThemeMode.dark},
    );
    expect(find.text('16000 Hz'), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, 'Automatic gain control'),
          )
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<SegmentedButton<String>>(
            find.byType(SegmentedButton<String>).last,
          )
          .selected,
      {'okabe'},
    );
  });

  testWidgets('the native core version is shown', (tester) async {
    rust.coreVersion = '9.8.7';
    await open(tester);
    expect(find.text('core 9.8.7'), findsOneWidget);
  });

  testWidgets('about names the release, licence and citation', (tester) async {
    final cff = File(p.join('..', 'CITATION.cff')).readAsStringSync();
    final readme = File(p.join('..', 'README.md')).readAsStringSync();
    final pubspec = File('pubspec.yaml').readAsStringSync();
    String field(String source, String key) => RegExp(
      '^$key:\\s*"?([^"\\n]+)"?\$',
      multiLine: true,
    ).firstMatch(source)!.group(1)!.trim();
    final version = field(cff, 'version');
    expect(version, startsWith(field(pubspec, 'version').split('+').first));
    final doi = 'https://doi.org/${field(cff, 'doi')}';
    expect(readme, contains(doi));
    for (final (language, about, phrases) in [
      (
        'en',
        'About openphon',
        [
          'University of Salamanca',
          'please cite',
          'Analysis runs on this device',
        ],
      ),
      (
        'es',
        'Acerca de openphon',
        [
          'Universidad de Salamanca',
          'cítelo así',
          'El análisis se realiza en este dispositivo',
        ],
      ),
    ]) {
      await open(tester, language: language);
      await tester.tap(find.text(about));
      await tester.pumpAndSettle();
      final dialog = find.byType(AboutDialog);
      expect(dialog, findsOneWidget);
      final text = tester
          .widgetList<Text>(
            find.descendant(of: dialog, matching: find.byType(Text)),
          )
          .map((t) => t.data ?? '')
          .join('\n');
      for (final phrase in [
        'openphon',
        version,
        field(cff, 'license'),
        doi,
        'Machado de Souza',
        ...phrases,
      ]) {
        expect(text, contains(phrase), reason: language);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('the licence page lists the bundled Rust crates', (tester) async {
    final json = File('assets/licenses/rust_licenses.json').readAsStringSync();
    final entries =
        (jsonDecode(json) as Map<String, dynamic>)['entries'] as List<dynamic>;
    final crate = ((entries.first as Map)['packages'] as List).first as String;
    registerRustLicenses();
    await open(tester);
    await tester.tap(find.text('About openphon'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View licenses'));
    for (var i = 0; i < 100 && find.text(crate).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(crate), findsOneWidget);
  });
}
