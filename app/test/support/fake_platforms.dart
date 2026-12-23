import 'dart:async';
import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

/// Support directory = [root]; temporary files under `<root>/tmp`.
class FakeDirectories extends PathProviderPlatform {
  FakeDirectories(this.root);
  final String root;
  @override
  Future<String> getApplicationSupportPath() async => root;
  @override
  Future<String> getApplicationDocumentsPath() async =>
      p.join(root, 'documents');
  @override
  Future<String> getTemporaryPath() async {
    final dir = Directory(p.join(root, 'tmp'));
    await dir.create(recursive: true);
    return dir.path;
  }
}

/// Exports still in the temporary files of [root].
List<String> leftExports(String root) => [
  for (final e in Directory(p.join(root, 'tmp')).listSync())
    if (p.basename(e.path).startsWith('openphon_export_')) e.path,
];

/// Writes [take] to the requested path on start.
class FakeRecorder extends RecordPlatform {
  final states = StreamController<RecordState>.broadcast();
  bool permission = true;
  Uint8List take = Uint8List(0);
  Object? startError;
  Completer<void>? finishStart;
  bool returnNoFile = false;
  double level = -30;
  RecordConfig? config;
  String? path;
  int starts = 0;
  int stops = 0;
  bool recording = false;

  @override
  Future<void> create(String recorderId) async {}
  @override
  Future<void> dispose(String recorderId) async {}
  @override
  Stream<RecordState> onStateChanged(String recorderId) => states.stream;
  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async =>
      permission;
  @override
  Future<bool> isRecording(String recorderId) async => recording;
  @override
  Future<Amplitude> getAmplitude(String recorderId) async =>
      Amplitude(current: level, max: level);

  @override
  Future<void> start(
    String recorderId,
    RecordConfig config, {
    required String path,
  }) async {
    starts++;
    final error = startError;
    if (error != null) {
      startError = null;
      throw error;
    }
    this.config = config;
    this.path = path;
    await File(path).writeAsBytes(take);
    recording = true;
    states.add(RecordState.record);
    await finishStart?.future;
  }

  @override
  Future<String?> stop(String recorderId) async {
    stops++;
    recording = false;
    states.add(RecordState.stop);
    return returnNoFile ? null : path;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// File dialogs answered by the test.
class FakePicker extends FileSelectorPlatform {
  List<XFile> Function() pick = () => [];
  String? directory;
  String? saveTo;
  final saveNames = <String?>[];

  /// Types offered by the last dialog.
  List<XTypeGroup>? accepted;

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    accepted = acceptedTypeGroups;
    return pick();
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => pick().firstOrNull;

  @override
  Future<String?> getDirectoryPathWithOptions(
    FileDialogOptions options,
  ) async => directory;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saveNames.add(options.suggestedName);
    final path = saveTo;
    return path == null ? null : FileSaveLocation(path);
  }
}

const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');

/// Chooses Share where Android asks whether to save or share.
Future<void> chooseShare(WidgetTester tester) async {
  final share = find.byIcon(Icons.share);
  await pumpUntil(tester, () => share.evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(share);
  await tester.pump();
}

/// Pumps until [condition] holds, with real file I/O in between. A failure
/// reports the visible text.
Future<void> pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue, reason: visibleText(tester));
}

/// Text of every [Text].
String visibleText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
    .join(' | ');
