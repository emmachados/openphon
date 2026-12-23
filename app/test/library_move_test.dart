import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/audio/recorder_service.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/data/take_recovery.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages, comes with drift
import 'package:sqlite3/sqlite3.dart' as sq;

/// Folders of an app that moves its database.
class _Dirs extends PathProviderPlatform {
  _Dirs(this.root);
  final String root;
  bool docsFail = false;
  @override
  Future<String> getTemporaryPath() async => root;
  @override
  Future<String> getApplicationSupportPath() async => p.join(root, 'support');
  @override
  Future<String> getApplicationDocumentsPath() async =>
      docsFail ? throw StateError('no documents') : p.join(root, 'docs');
}

void main() {
  late Directory root;
  late _Dirs dirs;
  late PathProviderPlatform previous;
  String at(String a, [String? b]) => p.join(root.path, a, b);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('openphon_mig_');
    await Directory(at('support')).create();
    await Directory(at('docs')).create();
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = dirs = _Dirs(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  RecordingsCompanion rec(String n) => RecordingsCompanion.insert(
    name: n,
    relativePath: 'recordings/$n.wav',
    createdAt: DateTime(2026),
    sampleRate: 44100,
  );

  /// One start of the app: migrate, open, record, close.
  Future<List<String>> launch({List<String> record = const []}) async {
    final dir = await migrateDatabaseFromDocuments();
    final db = AppDatabase.forTesting(
      NativeDatabase(File(p.join(dir.path, 'openphon.sqlite'))),
    );
    for (final r in record) {
      await db.addRecording(rec(r));
    }
    final names = (await db.watchLibrary().first).map((r) => r.name).toList()
      ..sort();
    await db.close();
    return names;
  }

  Future<void> publishedVersion(List<String> names) async {
    final db = AppDatabase.forTesting(
      NativeDatabase(File(at('docs', 'openphon.sqlite'))),
    );
    for (final n in names) {
      await db.addRecording(rec(n));
    }
    await db.close();
  }

  /// Leaves a hot rollback journal in docs, as a crash inside a write does.
  Future<void> killInsideWrite() async {
    final src = sq.sqlite3.open(at('docs', 'openphon.sqlite'));
    src.execute('PRAGMA cache_size=1; PRAGMA cache_spill=1;');
    src.execute('BEGIN');
    for (var i = 0; i < 400; i++) {
      src.execute(
        'INSERT INTO recordings(name, relative_path, created_at, sample_rate) '
        "VALUES ('half-written $i ${'x' * 300}', 'x', 0, 1)",
      );
    }
    final db = File(at('docs', 'openphon.sqlite')).readAsBytesSync();
    final j = File(at('docs', 'openphon.sqlite-journal')).readAsBytesSync();
    src.execute('ROLLBACK');
    src.dispose();
    File(at('docs', 'openphon.sqlite')).writeAsBytesSync(db, flush: true);
    File(
      at('docs', 'openphon.sqlite-journal'),
    ).writeAsBytesSync(j, flush: true);
  }

  test('plain update, and a second launch', () async {
    await publishedVersion(['a', 'b']);
    expect(await launch(), ['a', 'b']);
    expect(await launch(record: ['c']), ['a', 'b', 'c']);
    expect(File(at('docs', 'openphon.sqlite')).existsSync(), isFalse);
  });

  test('a kill inside a write before the update rolls back', () async {
    await publishedVersion(['a', 'b']);
    await killInsideWrite();
    expect(await launch(), ['a', 'b']);
  });

  test(
    'failed copy, new recordings in documents, copy at next launch',
    () async {
      await publishedVersion(['a']);
      final obstacle = Directory(at('support', 'openphon.sqlite.migrating'));
      await obstacle.create();
      expect(await launch(record: ['b']), ['a', 'b']);
      expect(File(at('support', 'openphon.sqlite')).existsSync(), isFalse);
      if (obstacle.existsSync()) await obstacle.delete();
      expect(await launch(record: ['c']), ['a', 'b', 'c']);
      expect(File(at('support', 'openphon.sqlite')).existsSync(), isTrue);
    },
  );

  test('kill at every step of the move', () async {
    // States of the directory, in order.
    final steps = <String, void Function(String s, String d)>{
      'staged db': (s, d) => File(s).copySync('$d.migrating'),
      'half staged': (s, d) => File(
        '$d.migrating',
      ).writeAsBytesSync(File(s).readAsBytesSync().sublist(0, 3000)),
      'journal in place': (s, d) {
        File(s).copySync('$d.migrating');
        File('$s-journal').copySync('$d-journal');
      },
      'db in place, originals left': (s, d) {
        File('$s-journal').copySync('$d-journal');
        File(s).copySync(d);
      },
      'db in place, original db gone, journal left': (s, d) {
        File('$s-journal').copySync('$d-journal');
        File(s).copySync(d);
        File(s).deleteSync();
      },
    };
    for (final e in steps.entries) {
      for (final d in ['docs', 'support']) {
        for (final f in Directory(at(d)).listSync()) {
          f.deleteSync(recursive: true);
        }
      }
      await publishedVersion(['a', 'b']);
      await killInsideWrite();
      e.value(at('docs', 'openphon.sqlite'), at('support', 'openphon.sqlite'));
      expect(await launch(record: ['c']), ['a', 'b', 'c'], reason: e.key);
      expect(await launch(), ['a', 'b', 'c'], reason: '${e.key}, second');
    }
  });

  test('without the documents folder the start can be retried', () async {
    await publishedVersion(['a', 'b']);
    dirs.docsFail = true;
    await expectLater(launch(), throwsStateError);
    dirs.docsFail = false;
    expect(await launch(), ['a', 'b']);
  });

  test('a leftover journal does not touch newer entries', () async {
    await publishedVersion(['a', 'b']);
    await killInsideWrite();
    final obstacle = Directory(at('support', 'openphon.sqlite'));
    await obstacle.create();
    // Opened in documents.
    expect(await launch(record: ['c', 'd']), ['a', 'b', 'c', 'd']);
    await obstacle.delete();
    expect(await launch(), ['a', 'b', 'c', 'd']);
  });

  test('entries made in the old library are added', () async {
    await publishedVersion(['a']);
    expect(await launch(record: ['b']), ['a', 'b']);
    await publishedVersion(['a', 'made in rc.5', 'file gone']);
    await Directory(at('support', 'recordings')).create();
    for (final n in ['a', 'b', 'made in rc.5']) {
      await File(at('support', 'recordings/$n.wav')).writeAsString('');
    }
    final db = AppDatabase.forTesting(
      NativeDatabase(File(at('support', 'openphon.sqlite'))),
    );
    await mergeEarlierLibrary(
      db: db,
      documents: Directory(at('docs')),
      root: Directory(at('support')),
    );
    final names = (await db.watchLibrary().first).map((r) => r.name).toList()
      ..sort();
    expect(names, ['a', 'b', 'made in rc.5']);
    await db.close();
    expect(File(at('docs', 'openphon.sqlite')).existsSync(), isFalse);
  });

  test('the earlier library stays until all its audio has moved', () async {
    await publishedVersion(['moved', 'stuck', 'same name']);
    for (final f in [
      'support/recordings/moved.wav',
      'support/recordings/same name.wav',
      'docs/recordings/stuck.wav',
      'docs/recordings/same name.wav',
    ]) {
      await File(at(f)).create(recursive: true);
    }
    final earlier = File(at('docs', 'openphon.sqlite'));
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.addRecording(rec('same name'));
    Future<List<String>> merge() async {
      await mergeEarlierLibrary(
        db: db,
        documents: Directory(at('docs')),
        root: Directory(at('support')),
      );
      return (await db.watchLibrary().first).map((r) => r.name).toList()
        ..sort();
    }

    expect(await merge(), ['moved', 'same name']);
    expect(earlier.existsSync(), isTrue);

    await File(
      at('docs/recordings/stuck.wav'),
    ).rename(at('support/recordings/stuck.wav'));
    expect(await merge(), ['moved', 'same name', 'stuck']);
    expect(earlier.existsSync(), isTrue);

    await File(at('docs/recordings/same name.wav')).delete();
    expect(await merge(), ['moved', 'same name', 'stuck']);
    expect(earlier.existsSync(), isFalse);
    await db.close();
  });
}
