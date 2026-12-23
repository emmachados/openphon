import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/main.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

import 'support/fake_rust.dart';

class _Directories extends PathProviderPlatform {
  _Directories(this.root);
  final String root;
  @override
  Future<String> getApplicationSupportPath() async => p.join(root, 'support');
  @override
  Future<String> getApplicationDocumentsPath() async =>
      p.join(root, 'documents');
  @override
  Future<String> getTemporaryPath() async => p.join(root, 'tmp');
}

class _Recorder extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}
  @override
  Future<void> dispose(String recorderId) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _until(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(condition(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('app.openphon/storage');
  late Directory root;
  late PathProviderPlatform previousDirectories;
  late RecordPlatform previousRecorder;

  // With the mock, RustLib.init() fails as a second call does.
  setUpAll(installFakeRust);
  tearDownAll(RustLib.dispose);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('openphon_main_');
    for (final d in ['support', 'documents/recordings', 'tmp']) {
      await Directory(p.join(root.path, d)).create(recursive: true);
    }
    previousDirectories = PathProviderPlatform.instance;
    previousRecorder = RecordPlatform.instance;
    PathProviderPlatform.instance = _Directories(root.path);
    RecordPlatform.instance = _Recorder();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storage, null);
    PathProviderPlatform.instance = previousDirectories;
    RecordPlatform.instance = previousRecorder;
    await root.delete(recursive: true);
  });

  test('the Rust licence file is registered entry by entry', () async {
    final document =
        jsonDecode(
              File('assets/licenses/rust_licenses.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    final expected = [
      for (final e in document['entries'] as List<dynamic>)
        ((e as Map)['packages'] as List).cast<String>().join(','),
    ];
    registerRustLicenses();
    final registered = [
      for (final entry in await LicenseRegistry.licenses.toList())
        entry.packages.join(','),
    ];
    for (final packages in expected) {
      expect(registered, contains(packages));
    }
    final first = (document['entries'] as List).first as Map;
    final entry = (await LicenseRegistry.licenses.toList()).firstWhere(
      (l) => l.packages.join(',') == (first['packages'] as List).join(','),
    );
    final text = entry.paragraphs.map((p) => p.text).join(' ');
    final words = (first['text'] as String)
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(20)
        .join(' ');
    expect(text.replaceAll(RegExp(r'\s+'), ' '), contains(words));
  });

  testWidgets('a failed bridge offers a retry after the migration', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await File(
        p.join(root.path, 'documents/recordings/old.wav'),
      ).writeAsString('old');
      await File(
        p.join(root.path, 'documents/openphon.sqlite'),
      ).writeAsString('db');
    });
    await tester.pumpWidget(const OpenphonBootstrap());
    await _until(
      tester,
      () => find
          .text('openphon could not start. Please retry.')
          .evaluate()
          .isNotEmpty,
    );
    expect(
      File(p.join(root.path, 'support/recordings/old.wav')).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(root.path, 'documents/recordings/old.wav')).existsSync(),
      isFalse,
    );
    expect(
      File(p.join(root.path, 'support/openphon.sqlite')).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(root.path, 'documents/openphon.sqlite')).existsSync(),
      isFalse,
    );
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await _until(tester, () => find.text('Retry').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a failed backup exclusion stops startup on iOS', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storage, (call) async {
          calls.add(call.method);
          return false;
        });
    await tester.runAsync(
      () => File(
        p.join(root.path, 'documents/recordings/old.wav'),
      ).writeAsString('old'),
    );
    await tester.pumpWidget(const OpenphonBootstrap());
    await _until(
      tester,
      () => find
          .text('openphon could not start. Please retry.')
          .evaluate()
          .isNotEmpty,
    );
    expect(calls, ['excludeLibraryFromBackup']);
    expect(
      File(p.join(root.path, 'documents/recordings/old.wav')).existsSync(),
      isTrue,
    );
    expect(
      Directory(p.join(root.path, 'support/recordings')).existsSync(),
      isFalse,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the bootstrap shows progress until the app is ready', (
    tester,
  ) async {
    final ready = Completer<Widget>();
    await tester.pumpWidget(OpenphonBootstrap(initialize: () => ready.future));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('openphon could not start. Please retry.'), findsNothing);
    ready.complete(const MaterialApp(home: Text('Library ready')));
    await tester.pumpAndSettle();
    expect(find.text('Library ready'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('the app follows the theme preference while running', (
    tester,
  ) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final prefs = AppPrefs(fileOverride: File(p.join(root.path, 'prefs.json')));
    await tester.pumpWidget(OpenphonApp(db: db, prefs: prefs));
    await tester.pumpAndSettle();
    MaterialApp materialApp() => tester.widget(find.byType(MaterialApp));
    expect(materialApp().themeMode, ThemeMode.system);
    expect(materialApp().darkTheme!.brightness, Brightness.dark);
    expect(materialApp().theme!.brightness, Brightness.light);
    expect(find.text('openphon'), findsOneWidget);
    await tester.runAsync(() => prefs.setThemeMode(ThemeMode.dark));
    await tester.pumpAndSettle();
    expect(materialApp().themeMode, ThemeMode.dark);
    expect(
      Theme.of(tester.element(find.text('openphon'))).brightness,
      Brightness.dark,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
