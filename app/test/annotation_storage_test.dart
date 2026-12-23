import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/data/annotation_storage.dart';
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;

import 'support/fake_rust.dart';

void main() {
  late FakeRustApi rust;
  late Directory dir;
  late String target;
  final writtenTo = <String>[];

  setUpAll(() => rust = installFakeRust());
  tearDownAll(RustLib.dispose);

  setUp(() async {
    rust.reset();
    writtenTo.clear();
    dir = await Directory.systemTemp.createTemp('openphon_grid_store_');
    target = p.join(dir.path, 'take.TextGrid');
    rust.writeTextGrid = (path, data) async {
      writtenTo.add(path);
      await File(path).writeAsString('tiers=${data.tiers.length}');
    };
  });

  tearDown(() => dir.delete(recursive: true));

  List<String> entries() =>
      dir.listSync().map((e) => p.basename(e.path)).toList()..sort();

  test('the grid is staged and renamed', () async {
    await writeAnnotationAtomically(path: target, data: textGrid(['phones']));
    expect(File(target).readAsStringSync(), 'tiers=1');
    expect(writtenTo, hasLength(1));
    expect(writtenTo.single, isNot(target));
    expect(p.dirname(p.dirname(writtenTo.single)), dir.path);
    expect(
      p.basename(p.dirname(writtenTo.single)),
      startsWith('.openphon_grid_'),
    );
    expect(entries(), ['take.TextGrid']);
  });

  test('an existing grid is replaced', () async {
    await File(target).writeAsString('old');
    await writeAnnotationAtomically(
      path: target,
      data: textGrid(['phones', 'words']),
    );
    expect(File(target).readAsStringSync(), 'tiers=2');
    expect(entries(), ['take.TextGrid']);
  });

  test('a failed write keeps the saved grid', () async {
    await File(target).writeAsString('saved');
    rust.writeTextGrid = (path, data) async {
      await File(path).writeAsString('trunc');
      throw const FileSystemException('disk full');
    };
    await expectLater(
      writeAnnotationAtomically(path: target, data: textGrid(['phones'])),
      throwsA(isA<FileSystemException>()),
    );
    expect(File(target).readAsStringSync(), 'saved');
    expect(entries(), ['take.TextGrid']);
  });

  test('a failed rename removes the staged copy', () async {
    await Directory(target).create();
    await File(p.join(target, 'keep')).writeAsString('x');
    await expectLater(
      writeAnnotationAtomically(path: target, data: textGrid(['phones'])),
      throwsA(isA<FileSystemException>()),
    );
    expect(entries(), ['take.TextGrid']);
    expect(Directory(target).existsSync(), isTrue);
  });

  test('a missing folder fails before anything is written', () async {
    await expectLater(
      writeAnnotationAtomically(
        path: p.join(dir.path, 'missing', 'take.TextGrid'),
        data: textGrid(['phones']),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(writtenTo, isEmpty);
  });
}
