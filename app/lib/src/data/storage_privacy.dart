import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const storageChannel = MethodChannel('app.openphon/storage');

/// Excludes the library from iOS backups, before the database is opened.
/// Android has its manifest and backup rules.
Future<void> preparePrivateStorage() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final excluded = await storageChannel.invokeMethod<bool>(
    'excludeLibraryFromBackup',
  );
  if (excluded != true) {
    throw StateError('The library could not be excluded from system backups.');
  }
}

/// Opens the app's page in the system settings, where a denied permission can
/// be granted.
Future<void> openAppSettings() =>
    storageChannel.invokeMethod<void>('openAppSettings');

/// Changes the text of the recording notification, if it is shown.
Future<void> updateRecordingNotification(String text) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await storageChannel.invokeMethod<void>(
      'updateRecordingNotification',
      text,
    );
  } on MissingPluginException {
    // Tests and hosts without the channel.
  }
}

/// Calls [onInterrupted] when iOS takes the microphone; null ends it. The
/// recorder plugin misses pauses made by the system.
void listenForInterruptions(VoidCallback? onInterrupted) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  storageChannel.setMethodCallHandler(
    onInterrupted == null
        ? null
        : (call) async {
            if (call.method == 'recordingInterrupted') onInterrupted();
          },
  );
}

/// Android 13 and later need permission to show the recording notification.
/// Recording works without it.
Future<void> requestRecordingNotification() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await storageChannel.invokeMethod<void>('requestNotifications');
  } on MissingPluginException {
    // Tests and hosts without the channel.
  }
}
