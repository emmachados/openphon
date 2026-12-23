import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../analysis/analysis_settings.dart';
import '../analysis/view_prefs.dart';
import '../audio/recorder_service.dart' show RecordingOptions, libraryRoot;

/// App preferences, kept in `prefs.json` in the app support directory.
class AppPrefs extends ChangeNotifier {
  AppPrefs({this.fileOverride});

  /// Used in tests in place of the support directory.
  final File? fileOverride;

  ThemeMode themeMode = ThemeMode.system;

  /// Language code of the interface; null follows the device.
  String? language;

  static const languages = ['en', 'es'];

  /// Settings for recordings without their own; null = the built-in ones.
  AnalysisSettings? defaultAnalysisSettings;

  ViewPrefs viewPrefs = const ViewPrefs();

  RecordingOptions recordingOptions = const RecordingOptions();

  Future<File> _file() async =>
      fileOverride ?? File(p.join((await libraryRoot()).path, 'prefs.json'));

  static ThemeMode _parseTheme(Object? v) => switch (v) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  static String _themeName(ThemeMode m) => switch (m) {
    ThemeMode.light => 'light',
    ThemeMode.dark => 'dark',
    ThemeMode.system => 'system',
  };

  /// Missing or corrupt files leave the defaults.
  Future<void> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final map = jsonDecode(await file.readAsString());
      if (map is! Map<String, dynamic>) return;
      themeMode = _parseTheme(map['themeMode']);
      final lang = map['language'];
      language = languages.contains(lang) ? lang as String : null;
      final defaults = map['defaultAnalysisSettings'];
      defaultAnalysisSettings = defaults is String
          ? AnalysisSettings.fromJson(defaults)
          : null;
      final view = map['viewPrefs'];
      viewPrefs = view is Map<String, dynamic>
          ? ViewPrefs.fromMap(view)
          : const ViewPrefs();
      final rec = map['recordingOptions'];
      recordingOptions = rec is Map<String, dynamic>
          ? RecordingOptions.fromMap(rec)
          : const RecordingOptions();
      notifyListeners();
    } catch (_) {
      // The app must still start.
    }
  }

  Future<void> _saving = Future.value();

  /// One write at a time, each by renaming a complete copy.
  Future<void> _save() => _saving = _saving.then((_) => _write());

  Future<void> _write() async {
    try {
      final file = await _file();
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'themeMode': _themeName(themeMode),
          'language': ?language,
          if (defaultAnalysisSettings != null)
            'defaultAnalysisSettings': defaultAnalysisSettings!.toJson(),
          if (viewPrefs != const ViewPrefs()) 'viewPrefs': viewPrefs.toMap(),
          if (recordingOptions != const RecordingOptions())
            'recordingOptions': recordingOptions.toMap(),
        }),
        flush: true,
      );
      await tmp.rename(file.path);
    } catch (_) {
      // A lost preference is not reported.
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (mode == themeMode) return;
    themeMode = mode;
    notifyListeners();
    await _save();
  }

  Future<void> setLanguage(String? code) async {
    if (code == language) return;
    language = code;
    notifyListeners();
    await _save();
  }

  Future<void> setDefaultAnalysisSettings(AnalysisSettings? settings) async {
    defaultAnalysisSettings = settings;
    notifyListeners();
    await _save();
  }

  Future<void> setViewPrefs(ViewPrefs next) async {
    if (next == viewPrefs) return;
    viewPrefs = next;
    notifyListeners();
    await _save();
  }

  Future<void> setRecordingOptions(RecordingOptions next) async {
    if (next == recordingOptions) return;
    recordingOptions = next;
    notifyListeners();
    await _save();
  }
}
