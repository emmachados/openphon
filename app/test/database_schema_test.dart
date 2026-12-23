import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/data/database.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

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

RecordingsCompanion _take(String name, DateTime created) =>
    RecordingsCompanion.insert(
      name: name,
      relativePath: 'recordings/$name.wav',
      createdAt: created,
      sampleRate: 44100,
    );

Future<int> _userVersion(AppDatabase db) async =>
    (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
      'user_version',
    );

void main() {
  group('migration', () {
    test('a version 1 library is upgraded with its rows', () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute(
              'CREATE TABLE "recordings" ('
              '"id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, '
              '"name" TEXT NOT NULL, '
              '"relative_path" TEXT NOT NULL, '
              '"created_at" INTEGER NOT NULL, '
              '"duration_ms" INTEGER NULL, '
              '"sample_rate" INTEGER NOT NULL, '
              '"channels" INTEGER NOT NULL DEFAULT 1)',
            );
            raw.execute(
              'INSERT INTO recordings (name, relative_path, created_at, '
              "duration_ms, sample_rate, channels) VALUES ('old take', "
              "'recordings/old.wav', 1767225600, 1500, 22050, 2)",
            );
            raw.execute('PRAGMA user_version = 1');
          },
        ),
      );
      addTearDown(db.close);
      final rows = await db.watchLibrary().first;
      expect(rows, hasLength(1));
      final row = rows.single;
      expect(row.name, 'old take');
      expect(row.relativePath, 'recordings/old.wav');
      expect(row.createdAt.toUtc(), DateTime.utc(2026));
      expect(row.durationMs, 1500);
      expect(row.sampleRate, 22050);
      expect(row.channels, 2);
      expect(row.analysisSettingsJson, isNull);
      expect(await _userVersion(db), 2);
      await db.updateAnalysisSettings(row.id, '{"pitchFloorHz":100}');
      expect(
        (await db.watchLibrary().first).single.analysisSettingsJson,
        '{"pitchFloorHz":100}',
      );
    });

    test('a new database starts at schema version 2', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      expect(db.schemaVersion, 2);
      await db.watchLibrary().first;
      expect(await _userVersion(db), 2);
    });
  });

  group('library rows', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('the library lists the newest recording first', () async {
      await db.addRecording(_take('middle', DateTime(2026, 2)));
      await db.addRecording(_take('oldest', DateTime(2026, 1)));
      await db.addRecording(_take('newest', DateTime(2026, 3)));
      final names = (await db.watchLibrary().first).map((r) => r.name);
      expect(names, ['newest', 'middle', 'oldest']);
    });

    test('optional columns take their documented defaults', () async {
      final id = await db.addRecording(_take('plain', DateTime(2026)));
      final row = (await db.watchLibrary().first).singleWhere(
        (r) => r.id == id,
      );
      expect(row.channels, 1);
      expect(row.durationMs, isNull);
      expect(row.analysisSettingsJson, isNull);
    });

    test('delete removes only the given recording', () async {
      final a = await db.addRecording(_take('a', DateTime(2026, 1)));
      final b = await db.addRecording(_take('b', DateTime(2026, 2)));
      await db.deleteRecording(a);
      final rows = await db.watchLibrary().first;
      expect(rows.map((r) => r.id), [b]);
      await db.deleteRecording(a);
      expect(await db.watchLibrary().first, hasLength(1));
    });

    test('ids of deleted recordings are never reused', () async {
      final a = await db.addRecording(_take('a', DateTime(2026, 1)));
      final b = await db.addRecording(_take('b', DateTime(2026, 2)));
      await db.deleteRecording(b);
      final c = await db.addRecording(_take('c', DateTime(2026, 3)));
      expect(c, greaterThan(b));
      expect({a, b, c}, hasLength(3));
    });

    test('rename and settings updates touch one row and one column', () async {
      final a = await db.addRecording(
        _take('a', DateTime(2026, 1)).copyWith(durationMs: const Value(900)),
      );
      final b = await db.addRecording(_take('b', DateTime(2026, 2)));
      await db.renameRecording(a, 'renamed');
      await db.updateAnalysisSettings(a, '{}');
      final rows = {for (final r in await db.watchLibrary().first) r.id: r};
      expect(rows[a]!.name, 'renamed');
      expect(rows[a]!.analysisSettingsJson, '{}');
      expect(rows[a]!.durationMs, 900);
      expect(rows[a]!.relativePath, 'recordings/a.wav');
      expect(rows[b]!.name, 'b');
      expect(rows[b]!.analysisSettingsJson, isNull);
      await db.renameRecording(999, 'ghost');
      expect(await db.watchLibrary().first, hasLength(2));
    });

    test('the library stream reports every change', () async {
      final seen = <List<String>>[];
      final sub = db.watchLibrary().listen(
        (rows) => seen.add(rows.map((r) => r.name).toList()),
      );
      addTearDown(sub.cancel);
      Future<void> settled() => pumpEventQueue();
      await settled();
      final id = await db.addRecording(_take('a', DateTime(2026)));
      await settled();
      await db.renameRecording(id, 'b');
      await settled();
      await db.deleteRecording(id);
      await settled();
      expect(seen, [
        <String>[],
        ['a'],
        ['b'],
        <String>[],
      ]);
    });
  });

  group('production database', () {
    late Directory root;
    late PathProviderPlatform previous;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('openphon_db_location_');
      for (final d in ['support', 'documents', 'tmp']) {
        await Directory(p.join(root.path, d)).create();
      }
      previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Directories(root.path);
    });

    tearDown(() async {
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });

    test(
      'the database file lives in the application-support directory',
      () async {
        final db = AppDatabase();
        await db.watchLibrary().first;
        await db.close();
        final support = Directory(p.join(root.path, 'support')).listSync();
        final documents = Directory(p.join(root.path, 'documents')).listSync();
        expect(
          support.map((e) => p.basename(e.path)),
          contains('openphon.sqlite'),
        );
        expect(documents, isEmpty);
      },
    );
  });
}
