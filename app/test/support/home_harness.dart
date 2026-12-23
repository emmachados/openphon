import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:openphon/src/ui/home_page.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

import 'fake_platforms.dart';
import 'fake_rust.dart';

/// Opens without native work; the view shows its error state.
class ClosedAnalysis extends AnalysisController {
  ClosedAnalysis(super.recording) {
    error = StateError('analysis unavailable');
  }
  @override
  Future<void> open() async {}
}

/// The home page over a library in a temporary folder, without plugins or
/// native bridge. Create it once in `main`.
class HomeHarness {
  HomeHarness() {
    setUpAll(() => bridge = installFakeRust());
    tearDownAll(RustLib.dispose);
    setUp(_setUp);
    tearDown(_tearDown);
  }

  late FakeRustApi bridge;
  late Directory root;
  late AppDatabase db;
  late AppPrefs prefs;
  late FakeRecorder recorder;
  late FakePicker picker;
  late PathProviderPlatform _directories;
  late RecordPlatform _recorder;
  late FileSelectorPlatform _picker;

  String lib(String rel) => p.join(root.path, rel);

  Future<void> _setUp() async {
    bridge.reset();
    bridge.wavInfo = wavInfoFromHeader;
    root = await Directory.systemTemp.createTemp('openphon_home_');
    await Directory(lib('recordings')).create();
    await Directory(lib('out')).create();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    prefs = AppPrefs(fileOverride: File(lib('prefs.json')));
    _directories = PathProviderPlatform.instance;
    _recorder = RecordPlatform.instance;
    _picker = FileSelectorPlatform.instance;
    PathProviderPlatform.instance = FakeDirectories(root.path);
    RecordPlatform.instance = recorder = FakeRecorder();
    FileSelectorPlatform.instance = picker = FakePicker();
  }

  Future<void> _tearDown() async {
    debugDefaultTargetPlatformOverride = null;
    await recorder.states.close();
    PathProviderPlatform.instance = _directories;
    RecordPlatform.instance = _recorder;
    FileSelectorPlatform.instance = _picker;
    await db.close();
    await root.delete(recursive: true);
  }

  /// Adds an entry, and its WAV when [wav] is given.
  Future<int> add(
    WidgetTester tester,
    String name, {
    DateTime? created,
    int? durationMs,
    String? file,
    List<int>? wav,
    String? grid,
  }) async => (await tester.runAsync(() async {
    final rel = p.join('recordings', file ?? '$name.wav');
    if (wav != null) await File(lib(rel)).writeAsBytes(wav);
    if (grid != null) {
      await File(lib(p.setExtension(rel, '.TextGrid'))).writeAsString(grid);
    }
    return db.addRecording(
      RecordingsCompanion.insert(
        name: name,
        relativePath: rel,
        createdAt: created ?? DateTime(2026),
        durationMs: Value.absentIfNull(durationMs),
        sampleRate: 16000,
      ),
    );
  }))!;

  Future<List<Recording>> rows(WidgetTester tester) async =>
      (await tester.runAsync(() => db.watchLibrary().first))!;

  Future<void> start(
    WidgetTester tester, {
    Size size = const Size(600, 900),
    String language = 'en',
    double textScale = 1,
    EdgeInsets padding = EdgeInsets.zero,
    TargetPlatform? platform,
    AnalysisController Function(Recording)? controller,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale(language),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: padding,
            viewPadding: padding,
          ),
          child: child!,
        ),
        home: HomePage(
          db: db,
          prefs: prefs,
          controllerFactory: controller ?? ClosedAnalysis.new,
        ),
      ),
    );
    await pumpUntil(tester, () => find.byType(Scaffold).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
  }

  // The record plugin has one global semaphore: its disposal must finish before
  // the next test.
  Future<void> finish(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settleIo(tester);
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
  }

  /// Lets file and database work finish.
  Future<void> settleIo(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// Half a second of frames; a running take never settles.
  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> record(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.mic));
    await pumpUntil(
      tester,
      () => find.byIcon(Icons.stop).evaluate().isNotEmpty,
    );
  }

  Future<void> stop(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.stop));
    await pumpUntil(tester, () => find.byIcon(Icons.stop).evaluate().isEmpty);
    await settleIo(tester);
  }

  Finder tile(String name) =>
      find.ancestor(of: find.text(name), matching: find.byType(ListTile));

  /// Opens the menu of [name] and, when given, chooses [action].
  Future<void> tileMenu(
    WidgetTester tester,
    String name, [
    String? action,
  ]) async {
    await tester.tap(
      find.descendant(
        of: tile(name),
        matching: find.byType(PopupMenuButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    if (action == null) return;
    await tester.tap(find.text(action).last);
    await tester.pump();
  }

  /// Chooses [item] in the menu of the library.
  Future<void> menu(WidgetTester tester, String item) async {
    await tester.tap(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(PopupMenuButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(item));
    await tester.pump();
  }

  Future<void> waitFor(WidgetTester tester, String text) =>
      pumpUntil(tester, () => find.textContaining(text).evaluate().isNotEmpty);
}
