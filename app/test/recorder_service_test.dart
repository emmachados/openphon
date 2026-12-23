import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/audio/recorder_service.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

class _Directories extends PathProviderPlatform {
  _Directories(this.root);
  final String root;
  bool fail = false;
  @override
  Future<String> getApplicationSupportPath() async => p.join(root, 'support');
  @override
  Future<String> getApplicationDocumentsPath() async {
    if (fail) throw StateError('documents unavailable');
    return p.join(root, 'documents');
  }
}

class _Recorder extends RecordPlatform {
  final states = StreamController<RecordState>.broadcast();
  bool permission = true;
  String? stopResult;
  RecordConfig? config;
  String? path;
  double level = -20;

  @override
  Future<void> create(String recorderId) async {}
  @override
  Future<void> dispose(String recorderId) async {}
  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async =>
      permission;
  @override
  Stream<RecordState> onStateChanged(String recorderId) => states.stream;
  @override
  Future<void> start(
    String recorderId,
    RecordConfig config, {
    required String path,
  }) async {
    this.config = config;
    this.path = path;
  }

  @override
  Future<String?> stop(String recorderId) async => stopResult;
  @override
  Future<bool> isRecording(String recorderId) async => true;
  @override
  Future<Amplitude> getAmplitude(String recorderId) async =>
      Amplitude(current: level, max: 0);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory root;
  late _Directories directories;
  late _Recorder platform;
  late PathProviderPlatform previousDirectories;
  late RecordPlatform previousRecorder;

  String support(String rel) => p.join(root.path, 'support', rel);
  String documents(String rel) => p.join(root.path, 'documents', rel);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('openphon_recorder_');
    await Directory(p.join(root.path, 'support')).create();
    previousDirectories = PathProviderPlatform.instance;
    previousRecorder = RecordPlatform.instance;
    PathProviderPlatform.instance = directories = _Directories(root.path);
    RecordPlatform.instance = platform = _Recorder();
  });

  tearDown(() async {
    await platform.states.close();
    PathProviderPlatform.instance = previousDirectories;
    RecordPlatform.instance = previousRecorder;
    await root.delete(recursive: true);
  });

  group('RecorderService', () {
    test('a take is named by its start time', () async {
      final service = RecorderService();
      addTearDown(service.dispose);
      final before = DateTime.now();
      final path = await service.start();
      expect(p.dirname(path), support('recordings'));
      expect(Directory(support('recordings')).existsSync(), isTrue);
      final name = p.basename(path);
      expect(name, isNot(contains(':')));
      final match = RegExp(
        r'^rec_(\d{4})-(\d{2})-(\d{2})T(\d{2})-(\d{2})-(\d{2})\.\d+\.wav$',
      ).firstMatch(name);
      expect(match, isNotNull, reason: name);
      final stamp = DateTime(
        int.parse(match!.group(1)!),
        int.parse(match.group(2)!),
        int.parse(match.group(3)!),
        int.parse(match.group(4)!),
        int.parse(match.group(5)!),
        int.parse(match.group(6)!),
      );
      expect(stamp.difference(before).inSeconds.abs(), lessThanOrEqualTo(1));
      expect(platform.path, path);
    });

    test('capture uses the chosen options', () async {
      final service = RecorderService();
      addTearDown(service.dispose);
      await service.start(
        options: const RecordingOptions(
          sampleRate: 22050,
          autoGain: true,
          noiseSuppress: true,
        ),
      );
      final config = platform.config!;
      expect(config.encoder, AudioEncoder.wav);
      expect(config.sampleRate, 22050);
      expect(config.numChannels, 1);
      expect(config.autoGain, isTrue);
      expect(config.echoCancel, isFalse);
      expect(config.noiseSuppress, isTrue);
      expect(config.audioInterruption, AudioInterruptionMode.pause);
    });

    test(
      'stop passes on the platform result, including nothing recorded',
      () async {
        final service = RecorderService();
        addTearDown(service.dispose);
        platform.stopResult = '/x/rec.wav';
        expect(await service.stop(), '/x/rec.wav');
        platform.stopResult = null;
        expect(await service.stop(), isNull);
      },
    );

    test('a denied microphone permission is reported', () async {
      final service = RecorderService();
      addTearDown(service.dispose);
      platform.permission = false;
      expect(await service.hasPermission(), isFalse);
      platform.permission = true;
      expect(await service.hasPermission(), isTrue);
    });

    test('state changes report interruptions, resumption and stops', () async {
      final service = RecorderService();
      addTearDown(service.dispose);
      final seen = <TakeState>[];
      final sub = service.stateChanges().listen(seen.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      platform.states
        ..add(RecordState.record)
        ..add(RecordState.pause)
        ..add(RecordState.record)
        ..add(RecordState.stop);
      await pumpEventQueue();
      expect(seen, [
        TakeState.recording,
        TakeState.paused,
        TakeState.recording,
        TakeState.stopped,
      ]);
    });

    test('the input level is the amplitude reading in dBFS', () async {
      final service = RecorderService();
      addTearDown(service.dispose);
      platform.level = -6.5;
      expect(await service.levelDbfs().first, -6.5);
    });
  });

  group('library migration', () {
    test(
      'WAVs move from <documents>/recordings to <support>/recordings',
      () async {
        await Directory(documents('recordings/sub')).create(recursive: true);
        await File(documents('recordings/a.wav')).writeAsString('a');
        await File(documents('recordings/B.WAV')).writeAsString('b');
        await File(documents('recordings/notes.txt')).writeAsString('n');
        await migrateLibraryFromDocuments();
        expect(File(support('recordings/a.wav')).readAsStringSync(), 'a');
        expect(File(support('recordings/B.WAV')).readAsStringSync(), 'b');
        expect(File(documents('recordings/a.wav')).existsSync(), isFalse);
        expect(File(documents('recordings/B.WAV')).existsSync(), isFalse);
        expect(File(documents('recordings/notes.txt')).existsSync(), isTrue);
        expect(File(support('recordings/notes.txt')).existsSync(), isFalse);
        expect(Directory(documents('recordings/sub')).existsSync(), isTrue);
      },
    );

    test('TextGrid and pitch-edit sidecars move with their WAV', () async {
      await Directory(documents('recordings')).create(recursive: true);
      await File(documents('recordings/a.wav')).writeAsString('a');
      await File(documents('recordings/a.TextGrid')).writeAsString('tg');
      await File(documents('recordings/a.pitchedits.csv')).writeAsString('pe');
      await migrateLibraryFromDocuments();
      expect(File(support('recordings/a.wav')).readAsStringSync(), 'a');
      expect(File(support('recordings/a.TextGrid')).readAsStringSync(), 'tg');
      expect(
        File(support('recordings/a.pitchedits.csv')).readAsStringSync(),
        'pe',
      );
      expect(Directory(documents('recordings')).listSync(), isEmpty);
    });

    test('sidecars left by the WAV-only migration still move', () async {
      await Directory(documents('recordings')).create(recursive: true);
      await Directory(support('recordings')).create(recursive: true);
      await File(support('recordings/a.wav')).writeAsString('a');
      await File(support('recordings/b.TextGrid')).writeAsString('current');
      await File(documents('recordings/a.TextGrid')).writeAsString('tg');
      await File(documents('recordings/a.pitchedits.csv')).writeAsString('pe');
      await File(documents('recordings/b.TextGrid')).writeAsString('old');
      await migrateLibraryFromDocuments();
      expect(File(support('recordings/a.TextGrid')).readAsStringSync(), 'tg');
      expect(
        File(support('recordings/a.pitchedits.csv')).readAsStringSync(),
        'pe',
      );
      expect(
        File(support('recordings/b.TextGrid')).readAsStringSync(),
        'current',
      );
      expect(
        File(documents('recordings/b.TextGrid')).readAsStringSync(),
        'old',
      );
    });

    test('a file already in the new library is never overwritten', () async {
      await Directory(documents('recordings')).create(recursive: true);
      await Directory(support('recordings')).create(recursive: true);
      await File(documents('recordings/a.wav')).writeAsString('old');
      await File(support('recordings/a.wav')).writeAsString('current');
      await migrateLibraryFromDocuments();
      expect(File(support('recordings/a.wav')).readAsStringSync(), 'current');
      expect(File(documents('recordings/a.wav')).readAsStringSync(), 'old');
    });

    test('a file that cannot be moved stays', () async {
      await Directory(documents('recordings')).create(recursive: true);
      await Directory(support('recordings/a.wav')).create(recursive: true);
      await File(documents('recordings/a.wav')).writeAsString('old');
      await File(documents('recordings/b.wav')).writeAsString('b');
      await expectLater(migrateLibraryFromDocuments(), completes);
      expect(File(documents('recordings/a.wav')).readAsStringSync(), 'old');
      expect(Directory(support('recordings/a.wav')).existsSync(), isTrue);
    });

    test('nothing to migrate leaves the support directory untouched', () async {
      await migrateLibraryFromDocuments();
      expect(Directory(support('recordings')).existsSync(), isFalse);
      await migrateLibraryFromDocuments();
    });

    test('a migration failure does not stop startup', () async {
      directories.fail = true;
      await expectLater(migrateLibraryFromDocuments(), completes);
    });
  });

  group('database migration', () {
    Future<void> documentsDatabase(Map<String, String> files) async {
      await Directory(documents('')).create(recursive: true);
      for (final e in files.entries) {
        await File(documents(e.key)).writeAsString(e.value);
      }
    }

    test('the database and its journal files move to support', () async {
      await documentsDatabase({
        'openphon.sqlite': 'db',
        'openphon.sqlite-wal': 'wal',
        'openphon.sqlite-shm': 'shm',
        'other.sqlite': 'x',
      });
      final dir = await migrateDatabaseFromDocuments();
      expect(p.equals(dir.path, support('')), isTrue);
      expect(File(support('openphon.sqlite')).readAsStringSync(), 'db');
      expect(File(support('openphon.sqlite-wal')).readAsStringSync(), 'wal');
      // SQLite rebuilds the shared-memory index.
      expect(File(support('openphon.sqlite-shm')).existsSync(), isFalse);
      expect(File(support('openphon.sqlite-journal')).existsSync(), isFalse);
      expect(File(documents('openphon.sqlite')).existsSync(), isFalse);
      expect(File(documents('openphon.sqlite-wal')).existsSync(), isFalse);
      expect(File(documents('openphon.sqlite-shm')).existsSync(), isFalse);
      expect(File(documents('other.sqlite')).existsSync(), isTrue);
      expect(
        Directory(support('')).listSync().map((e) => p.basename(e.path)),
        isNot(contains(endsWith('.migrating'))),
      );
    });

    test('a database that cannot be copied stays', () async {
      await documentsDatabase({
        'openphon.sqlite': 'db',
        'openphon.sqlite-wal': 'wal',
      });
      // A directory in the way makes the copy of the WAL fail.
      await Directory(support('openphon.sqlite-wal.migrating')).create();
      final dir = await migrateDatabaseFromDocuments();
      expect(p.equals(dir.path, documents('')), isTrue);
      expect(File(support('openphon.sqlite')).existsSync(), isFalse);
      expect(File(support('openphon.sqlite.migrating')).existsSync(), isFalse);
      expect(File(documents('openphon.sqlite')).readAsStringSync(), 'db');
      expect(File(documents('openphon.sqlite-wal')).readAsStringSync(), 'wal');

      await Directory(support('openphon.sqlite-wal.migrating')).delete();
      final retried = await migrateDatabaseFromDocuments();
      expect(p.equals(retried.path, support('')), isTrue);
      expect(File(support('openphon.sqlite')).readAsStringSync(), 'db');
      expect(File(support('openphon.sqlite-wal')).readAsStringSync(), 'wal');
      expect(File(documents('openphon.sqlite')).existsSync(), isFalse);
    });

    test('a database already in support leaves documents untouched', () async {
      await documentsDatabase({
        'openphon.sqlite': 'old',
        'openphon.sqlite-wal': 'old wal',
      });
      await File(support('openphon.sqlite')).writeAsString('current');
      final dir = await migrateDatabaseFromDocuments();
      expect(p.equals(dir.path, support('')), isTrue);
      expect(File(support('openphon.sqlite')).readAsStringSync(), 'current');
      expect(File(support('openphon.sqlite-wal')).existsSync(), isFalse);
      expect(File(documents('openphon.sqlite')).readAsStringSync(), 'old');
      expect(File(documents('openphon.sqlite-wal')).existsSync(), isTrue);
    });

    test('an interrupted move completes on the next launch', () async {
      await documentsDatabase({'openphon.sqlite': 'db'});
      await File(support('openphon.sqlite-wal')).writeAsString('moved wal');
      await migrateDatabaseFromDocuments();
      expect(File(support('openphon.sqlite')).readAsStringSync(), 'db');
      // Without its database, the journal is an old copy.
      expect(File(support('openphon.sqlite-wal')).existsSync(), isFalse);
    });

    test('no database in documents is a no-op', () async {
      await migrateDatabaseFromDocuments();
      expect(Directory(support('')).listSync(), isEmpty);
    });

    test('once moved, the documents folder is not needed', () async {
      await Directory(support('')).create(recursive: true);
      await File(support('openphon.sqlite')).writeAsString('db');
      directories.fail = true;
      final dir = await migrateDatabaseFromDocuments();
      expect(p.equals(dir.path, support('')), isTrue);
    });
  });

  group('library paths', () {
    test('relative paths are relative to the support directory', () async {
      final abs = support('recordings/take.wav');
      expect(await toRelativePath(abs), p.join('recordings', 'take.wav'));
      expect(await toAbsolutePath(p.join('recordings', 'take.wav')), abs);
      expect((await libraryRoot()).path, p.join(root.path, 'support'));
    });

    test('the sibling TextGrid shares the WAV stem', () async {
      final wav = support('take.wav');
      expect(await findSiblingTextGrid(wav), isNull);
      await File(support('take.TextGrid')).writeAsString('g');
      await File(support('other.TextGrid')).writeAsString('g');
      expect((await findSiblingTextGrid(wav))!.path, support('take.TextGrid'));
    });

    test('a lower-case .textgrid sibling is found too', () async {
      final wav = support('take.wav');
      await File(support('take.textgrid')).writeAsString('g');
      final grid = await findSiblingTextGrid(wav);
      expect(grid, isNotNull);
      expect(p.basenameWithoutExtension(grid!.path), 'take');
      expect(p.extension(grid.path).toLowerCase(), '.textgrid');
    });
  });

  test('RecordingOptions copies change one field and equal options hash '
      'equally', () {
    const base = RecordingOptions();
    expect(base.copyWith(), base);
    expect(base.copyWith().hashCode, base.hashCode);
    expect(base.copyWith(sampleRate: 48000).sampleRate, 48000);
    expect(base.copyWith(echoCancel: true).echoCancel, isTrue);
    expect(base.copyWith(echoCancel: true).sampleRate, kSampleRate);
    expect(base.copyWith(noiseSuppress: true), isNot(base));
    final distinct = <RecordingOptions>{}
      ..add(base)
      ..add(base.copyWith())
      ..add(base.copyWith(autoGain: true));
    expect(distinct, hasLength(2));
  });
}
