import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/analysis/view_prefs.dart';
import 'package:openphon/src/audio/recorder_service.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Directories extends PathProviderPlatform {
  _Directories(this.path);
  final String path;
  @override
  Future<String> getApplicationSupportPath() async => path;
}

void main() {
  late Directory dir;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('openphon_prefs_persist_');
    file = File(p.join(dir.path, 'prefs.json'));
  });

  tearDown(() => dir.delete(recursive: true));

  Future<AppPrefs> reload() async {
    final prefs = AppPrefs(fileOverride: file);
    await prefs.load();
    return prefs;
  }

  test(
    'without an override prefs.json lives in the support directory',
    () async {
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Directories(dir.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      await AppPrefs().setThemeMode(ThemeMode.light);
      expect(file.existsSync(), isTrue);
      final again = AppPrefs();
      await again.load();
      expect(again.themeMode, ThemeMode.light);
    },
  );

  test('defaults and unchanged values are not written', () async {
    final prefs = AppPrefs(fileOverride: file);
    var notified = 0;
    prefs.addListener(() => notified++);
    await prefs.setThemeMode(ThemeMode.system);
    await prefs.setViewPrefs(const ViewPrefs());
    await prefs.setRecordingOptions(const RecordingOptions());
    expect(notified, 0);
    expect(file.existsSync(), isFalse);
    await prefs.setThemeMode(ThemeMode.dark);
    expect(notified, 1);
    expect(file.readAsStringSync(), '{"themeMode":"dark"}');
  });

  test('every preference survives one reload together', () async {
    final prefs = AppPrefs(fileOverride: file);
    await prefs.setThemeMode(ThemeMode.light);
    await prefs.setDefaultAnalysisSettings(
      const AnalysisSettings(
        pitchFloorHz: 120,
        maxFormants: 4,
        formantBandwidthFilter: true,
      ),
    );
    await prefs.setViewPrefs(
      const ViewPrefs(showPitch: false).withHighVisibilityPreset(),
    );
    await prefs.setRecordingOptions(
      const RecordingOptions(sampleRate: 48000, echoCancel: true),
    );
    final again = await reload();
    expect(again.themeMode, ThemeMode.light);
    expect(
      again.defaultAnalysisSettings,
      const AnalysisSettings(
        pitchFloorHz: 120,
        maxFormants: 4,
        formantBandwidthFilter: true,
      ),
    );
    expect(
      again.viewPrefs,
      const ViewPrefs(showPitch: false).withHighVisibilityPreset(),
    );
    expect(
      again.recordingOptions,
      const RecordingOptions(sampleRate: 48000, echoCancel: true),
    );
  });

  test('a load notifies listeners so the app can rebuild', () async {
    await file.writeAsString('{"themeMode":"dark"}');
    final prefs = AppPrefs(fileOverride: file);
    var notified = 0;
    prefs.addListener(() => notified++);
    await prefs.load();
    expect(notified, 1);
    expect(prefs.themeMode, ThemeMode.dark);
  });

  test('JSON other than an object gives the defaults', () async {
    await file.writeAsString('[1, 2]');
    final prefs = await reload();
    expect(prefs.themeMode, ThemeMode.system);
    expect(prefs.recordingOptions, const RecordingOptions());
  });

  test('an unwritable location loses the write without failing', () async {
    final prefs = AppPrefs(
      fileOverride: File(p.join(dir.path, 'missing', 'prefs.json')),
    );
    await expectLater(prefs.setThemeMode(ThemeMode.dark), completes);
    expect(prefs.themeMode, ThemeMode.dark);
  });

  test('overlapping saves keep the file valid', () async {
    final prefs = AppPrefs(fileOverride: file);
    await prefs.setThemeMode(ThemeMode.dark);
    final first = prefs.setDefaultAnalysisSettings(
      const AnalysisSettings(pitchFloorHz: 100),
    );
    await null;
    final second = prefs.setDefaultAnalysisSettings(null);
    await Future.wait([first, second]);
    final again = await reload();
    expect(again.defaultAnalysisSettings, isNull);
    expect(again.themeMode, ThemeMode.dark);
  });

  test('saves leave no temporary file and survive a failed write', () async {
    final missing = AppPrefs(
      fileOverride: File(p.join(dir.path, 'missing', 'prefs.json')),
    );
    await missing.setThemeMode(ThemeMode.dark);
    await missing.setThemeMode(ThemeMode.light);
    final prefs = AppPrefs(fileOverride: file);
    await Future.wait([
      prefs.setThemeMode(ThemeMode.dark),
      prefs.setDefaultAnalysisSettings(
        const AnalysisSettings(pitchFloorHz: 100),
      ),
      prefs.setThemeMode(ThemeMode.light),
    ]);
    expect(File('${file.path}.tmp').existsSync(), isFalse);
    final again = await reload();
    expect(again.themeMode, ThemeMode.light);
    expect(again.defaultAnalysisSettings?.pitchFloorHz, 100);
  });
}
