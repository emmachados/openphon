import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_es.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('es'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'openphon'**
  String get appTitle;

  /// No description provided for @startupFailed.
  ///
  /// In en, this message translates to:
  /// **'openphon could not start. Please retry.'**
  String get startupFailed;

  /// No description provided for @retry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retry;

  /// No description provided for @record.
  ///
  /// In en, this message translates to:
  /// **'Record'**
  String get record;

  /// Recording was paused by a native audio interruption; Stop saves the captured portion.
  ///
  /// In en, this message translates to:
  /// **'Paused, stop'**
  String get recordingPaused;

  /// No description provided for @stop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get stop;

  /// No description provided for @stopElapsed.
  ///
  /// In en, this message translates to:
  /// **'Stop  {elapsed}'**
  String stopElapsed(String elapsed);

  /// No description provided for @defaultRecordingName.
  ///
  /// In en, this message translates to:
  /// **'Recording {stamp}'**
  String defaultRecordingName(String stamp);

  /// No description provided for @recordingFailed.
  ///
  /// In en, this message translates to:
  /// **'Recording failed: {error}'**
  String recordingFailed(String error);

  /// No description provided for @microphonePermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'Microphone permission denied'**
  String get microphonePermissionDenied;

  /// No description provided for @openSystemSettings.
  ///
  /// In en, this message translates to:
  /// **'System settings'**
  String get openSystemSettings;

  /// No description provided for @noRecordingsYet.
  ///
  /// In en, this message translates to:
  /// **'No recordings yet'**
  String get noRecordingsYet;

  /// No description provided for @tapRecordHint.
  ///
  /// In en, this message translates to:
  /// **'Tap Record to capture audio for analysis.'**
  String get tapRecordHint;

  /// No description provided for @selectRecordingHint.
  ///
  /// In en, this message translates to:
  /// **'Select a recording to analyze'**
  String get selectRecordingHint;

  /// No description provided for @coreVersion.
  ///
  /// In en, this message translates to:
  /// **'core {version}'**
  String coreVersion(String version);

  /// No description provided for @recordingNotification.
  ///
  /// In en, this message translates to:
  /// **'Recording'**
  String get recordingNotification;

  /// No description provided for @recordingPausedNotification.
  ///
  /// In en, this message translates to:
  /// **'Recording paused'**
  String get recordingPausedNotification;

  /// No description provided for @recordingInterrupted.
  ///
  /// In en, this message translates to:
  /// **'A call or another app has interrupted the recording. What was recorded until then is kept.'**
  String get recordingInterrupted;

  /// No description provided for @recordingInProgress.
  ///
  /// In en, this message translates to:
  /// **'A recording is running. Stop it before leaving.'**
  String get recordingInProgress;

  /// No description provided for @recordingStoppedTitle.
  ///
  /// In en, this message translates to:
  /// **'The recording has stopped'**
  String get recordingStoppedTitle;

  /// No description provided for @recordingStoppedSaved.
  ///
  /// In en, this message translates to:
  /// **'The recorder failed. What was recorded until then is in the library.\n\n{error}'**
  String recordingStoppedSaved(String error);

  /// No description provided for @recordingStoppedKept.
  ///
  /// In en, this message translates to:
  /// **'The recorder failed. What was recorded until then is on this device, but it could not be added to the library. It will be added the next time openphon is opened.\n\n{error}'**
  String recordingStoppedKept(String error);

  /// No description provided for @recordingStoppedLost.
  ///
  /// In en, this message translates to:
  /// **'The recorder failed before any audio was stored.\n\n{error}'**
  String recordingStoppedLost(String error);

  /// No description provided for @recordingTooLong.
  ///
  /// In en, this message translates to:
  /// **'openphon can only analyze recordings of up to {minutes} min. This one is still being saved and can be exported.'**
  String recordingTooLong(int minutes);

  /// No description provided for @recoveredTakes.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 recording that had not been stored in the library has been recovered.} other{{count} recordings that had not been stored in the library have been recovered.}}'**
  String recoveredTakes(int count);

  /// No description provided for @recoveredTakeName.
  ///
  /// In en, this message translates to:
  /// **'Recovered recording {stamp}'**
  String recoveredTakeName(String stamp);

  /// No description provided for @libraryUnreadable.
  ///
  /// In en, this message translates to:
  /// **'The library could not be read. The recordings are still on this device.\n\n{error}'**
  String libraryUnreadable(String error);

  /// No description provided for @backupIncompleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Some recordings are not in the backup'**
  String get backupIncompleteTitle;

  /// No description provided for @backupIncompleteBody.
  ///
  /// In en, this message translates to:
  /// **'These could not be read:\n\n{names}'**
  String backupIncompleteBody(String names);

  /// No description provided for @backupUnsavedTitle.
  ///
  /// In en, this message translates to:
  /// **'Unsaved changes are not in the backup'**
  String get backupUnsavedTitle;

  /// No description provided for @backupUnsavedBody.
  ///
  /// In en, this message translates to:
  /// **'The unsaved annotation changes of these recordings are not in the backup. To recover them, open each recording:\n\n{names}'**
  String backupUnsavedBody(String names);

  /// No description provided for @backupAudio.
  ///
  /// In en, this message translates to:
  /// **'audio'**
  String get backupAudio;

  /// No description provided for @backupPitchEdits.
  ///
  /// In en, this message translates to:
  /// **'F0 corrections'**
  String get backupPitchEdits;

  /// No description provided for @backupSettings.
  ///
  /// In en, this message translates to:
  /// **'analysis settings'**
  String get backupSettings;

  /// No description provided for @backupNothingReadable.
  ///
  /// In en, this message translates to:
  /// **'None of the recordings could be read.'**
  String get backupNothingReadable;

  /// No description provided for @backupFileType.
  ///
  /// In en, this message translates to:
  /// **'openphon backup'**
  String get backupFileType;

  /// No description provided for @continueAction.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get continueAction;

  /// No description provided for @inputClipping.
  ///
  /// In en, this message translates to:
  /// **'Clipping'**
  String get inputClipping;

  /// No description provided for @withUnsavedChanges.
  ///
  /// In en, this message translates to:
  /// **'{name}, unsaved changes'**
  String withUnsavedChanges(String name);

  /// No description provided for @inputLevel.
  ///
  /// In en, this message translates to:
  /// **'Input level'**
  String get inputLevel;

  /// No description provided for @inputLevelValue.
  ///
  /// In en, this message translates to:
  /// **'{db} dBFS'**
  String inputLevelValue(String db);

  /// No description provided for @searchRecordings.
  ///
  /// In en, this message translates to:
  /// **'Search recordings'**
  String get searchRecordings;

  /// No description provided for @clearSearch.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get clearSearch;

  /// No description provided for @noSearchResults.
  ///
  /// In en, this message translates to:
  /// **'No recording name contains “{query}”'**
  String noSearchResults(String query);

  /// No description provided for @channelsMono.
  ///
  /// In en, this message translates to:
  /// **'mono'**
  String get channelsMono;

  /// No description provided for @channelsStereo.
  ///
  /// In en, this message translates to:
  /// **'stereo'**
  String get channelsStereo;

  /// No description provided for @channelsMany.
  ///
  /// In en, this message translates to:
  /// **'{count} channels'**
  String channelsMany(int count);

  /// No description provided for @qualityClipped.
  ///
  /// In en, this message translates to:
  /// **'{percent}% clipped'**
  String qualityClipped(String percent);

  /// No description provided for @qualitySilent.
  ///
  /// In en, this message translates to:
  /// **'almost silent'**
  String get qualitySilent;

  /// No description provided for @qualitySnr.
  ///
  /// In en, this message translates to:
  /// **'SNR ~{db} dB'**
  String qualitySnr(int db);

  /// No description provided for @importAudioTooltip.
  ///
  /// In en, this message translates to:
  /// **'Import audio'**
  String get importAudioTooltip;

  /// No description provided for @textGridBadge.
  ///
  /// In en, this message translates to:
  /// **'Has TextGrid'**
  String get textGridBadge;

  /// No description provided for @importResultOk.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{Imported 1 file} other{Imported {count} files}}'**
  String importResultOk(int count);

  /// No description provided for @importReportTitle.
  ///
  /// In en, this message translates to:
  /// **'Import report'**
  String get importReportTitle;

  /// No description provided for @notImported.
  ///
  /// In en, this message translates to:
  /// **'Not imported:'**
  String get notImported;

  /// No description provided for @wavCutShort.
  ///
  /// In en, this message translates to:
  /// **'The file is incomplete: it holds {actual} s of the {declared} s in its header.'**
  String wavCutShort(String actual, String declared);

  /// No description provided for @errorWav.
  ///
  /// In en, this message translates to:
  /// **'The file is not a valid WAV.'**
  String get errorWav;

  /// No description provided for @errorWavFormat.
  ///
  /// In en, this message translates to:
  /// **'Supported formats: 16-, 24- or 32-bit PCM WAV and 32-bit float WAV.'**
  String get errorWavFormat;

  /// No description provided for @errorTooLong.
  ///
  /// In en, this message translates to:
  /// **'It lasts {minutes} min. openphon can open up to {limit} min at this sample rate.'**
  String errorTooLong(String minutes, String limit);

  /// No description provided for @errorTextGrid.
  ///
  /// In en, this message translates to:
  /// **'The file is not a valid TextGrid.'**
  String get errorTextGrid;

  /// No description provided for @recordingActions.
  ///
  /// In en, this message translates to:
  /// **'Recording actions'**
  String get recordingActions;

  /// No description provided for @exportPairMenu.
  ///
  /// In en, this message translates to:
  /// **'Export WAV + TextGrid…'**
  String get exportPairMenu;

  /// No description provided for @delete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get delete;

  /// No description provided for @rename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get rename;

  /// No description provided for @renameRecordingTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename recording'**
  String get renameRecordingTitle;

  /// No description provided for @deleteRecordingTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete \"{name}\"?'**
  String deleteRecordingTitle(String name);

  /// No description provided for @deleteRecordingBody.
  ///
  /// In en, this message translates to:
  /// **'The audio file, its TextGrid annotations and its F0 corrections are removed permanently.'**
  String get deleteRecordingBody;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @discard.
  ///
  /// In en, this message translates to:
  /// **'Discard'**
  String get discard;

  /// No description provided for @unsavedAnnotationsTitle.
  ///
  /// In en, this message translates to:
  /// **'Save annotation changes?'**
  String get unsavedAnnotationsTitle;

  /// No description provided for @unsavedAnnotationsBody.
  ///
  /// In en, this message translates to:
  /// **'This recording has unsaved TextGrid edits. Save them before leaving, or discard the changes.'**
  String get unsavedAnnotationsBody;

  /// No description provided for @overwriteTitle.
  ///
  /// In en, this message translates to:
  /// **'Overwrite existing files?'**
  String get overwriteTitle;

  /// No description provided for @overwriteBody.
  ///
  /// In en, this message translates to:
  /// **'\"{stem}\" already exists in that folder.'**
  String overwriteBody(String stem);

  /// No description provided for @overwrite.
  ///
  /// In en, this message translates to:
  /// **'Overwrite'**
  String get overwrite;

  /// No description provided for @exportedPair.
  ///
  /// In en, this message translates to:
  /// **'Exported {stem}.wav + {stem}.TextGrid'**
  String exportedPair(String stem);

  /// No description provided for @exportedWavOnly.
  ///
  /// In en, this message translates to:
  /// **'Exported {stem}.wav (no TextGrid)'**
  String exportedWavOnly(String stem);

  /// No description provided for @exportFailed.
  ///
  /// In en, this message translates to:
  /// **'Export failed: {error}'**
  String exportFailed(String error);

  /// No description provided for @exportSave.
  ///
  /// In en, this message translates to:
  /// **'Save to this device…'**
  String get exportSave;

  /// No description provided for @exportShare.
  ///
  /// In en, this message translates to:
  /// **'Share…'**
  String get exportShare;

  /// No description provided for @filesSaved.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{File saved: {names}} other{Files saved: {names}}}'**
  String filesSaved(int count, String names);

  /// No description provided for @couldNotOpenRecording.
  ///
  /// In en, this message translates to:
  /// **'Could not open recording:\n{error}'**
  String couldNotOpenRecording(String error);

  /// No description provided for @play.
  ///
  /// In en, this message translates to:
  /// **'Play'**
  String get play;

  /// No description provided for @pause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get pause;

  /// No description provided for @playSelection.
  ///
  /// In en, this message translates to:
  /// **'Play selection'**
  String get playSelection;

  /// No description provided for @selectionSpan.
  ///
  /// In en, this message translates to:
  /// **'Selection {span} s'**
  String selectionSpan(String span);

  /// No description provided for @zoomToSelection.
  ///
  /// In en, this message translates to:
  /// **'Zoom to selection'**
  String get zoomToSelection;

  /// No description provided for @zoomToFit.
  ///
  /// In en, this message translates to:
  /// **'Show the whole recording'**
  String get zoomToFit;

  /// No description provided for @analysisSettingsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Analysis settings'**
  String get analysisSettingsTooltip;

  /// No description provided for @clearSelection.
  ///
  /// In en, this message translates to:
  /// **'Clear selection'**
  String get clearSelection;

  /// No description provided for @undoTooltip.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get undoTooltip;

  /// No description provided for @redoTooltip.
  ///
  /// In en, this message translates to:
  /// **'Redo'**
  String get redoTooltip;

  /// No description provided for @insertBoundaryTooltip.
  ///
  /// In en, this message translates to:
  /// **'Insert boundary at cursor'**
  String get insertBoundaryTooltip;

  /// No description provided for @deleteBoundaryTooltip.
  ///
  /// In en, this message translates to:
  /// **'Delete selected boundary'**
  String get deleteBoundaryTooltip;

  /// No description provided for @keyEnter.
  ///
  /// In en, this message translates to:
  /// **'Enter'**
  String get keyEnter;

  /// No description provided for @keyDelete.
  ///
  /// In en, this message translates to:
  /// **'Del'**
  String get keyDelete;

  /// No description provided for @textGridMenu.
  ///
  /// In en, this message translates to:
  /// **'TextGrid'**
  String get textGridMenu;

  /// No description provided for @saveTextGridMenu.
  ///
  /// In en, this message translates to:
  /// **'Save TextGrid'**
  String get saveTextGridMenu;

  /// No description provided for @exportTextGridMenu.
  ///
  /// In en, this message translates to:
  /// **'Export TextGrid…'**
  String get exportTextGridMenu;

  /// No description provided for @newTextGridMenu.
  ///
  /// In en, this message translates to:
  /// **'New TextGrid'**
  String get newTextGridMenu;

  /// No description provided for @exportMeasurementsMenu.
  ///
  /// In en, this message translates to:
  /// **'Export measurements…'**
  String get exportMeasurementsMenu;

  /// No description provided for @noIntervalTier.
  ///
  /// In en, this message translates to:
  /// **'No interval tier to measure'**
  String get noIntervalTier;

  /// No description provided for @noLabelledIntervals.
  ///
  /// In en, this message translates to:
  /// **'No labelled intervals on the tier'**
  String get noLabelledIntervals;

  /// No description provided for @intervalsPastEnd.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 interval that goes past the end of the recording was not measured.} other{{count} intervals that go past the end of the recording were not measured.}}'**
  String intervalsPastEnd(int count);

  /// No description provided for @measurementsExported.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{Exported measurements for 1 interval} other{Exported measurements for {count} intervals}}'**
  String measurementsExported(int count);

  /// No description provided for @exportLibraryMeasurements.
  ///
  /// In en, this message translates to:
  /// **'Export measurements (library)'**
  String get exportLibraryMeasurements;

  /// No description provided for @measuringProgress.
  ///
  /// In en, this message translates to:
  /// **'Measuring {done}/{total}…'**
  String measuringProgress(int done, int total);

  /// No description provided for @libraryMeasurementsExported.
  ///
  /// In en, this message translates to:
  /// **'Exported {count, plural, one{1 row} other{{count} rows}} from {files, plural, one{1 recording} other{{files} recordings}}'**
  String libraryMeasurementsExported(int count, int files);

  /// No description provided for @importTextGridMenu.
  ///
  /// In en, this message translates to:
  /// **'Import TextGrid…'**
  String get importTextGridMenu;

  /// No description provided for @textGridSaved.
  ///
  /// In en, this message translates to:
  /// **'TextGrid saved'**
  String get textGridSaved;

  /// No description provided for @textGridExported.
  ///
  /// In en, this message translates to:
  /// **'TextGrid exported'**
  String get textGridExported;

  /// No description provided for @textGridImported.
  ///
  /// In en, this message translates to:
  /// **'TextGrid imported'**
  String get textGridImported;

  /// No description provided for @saveFailed.
  ///
  /// In en, this message translates to:
  /// **'Save failed: {error}'**
  String saveFailed(String error);

  /// No description provided for @importFailed.
  ///
  /// In en, this message translates to:
  /// **'Import failed: {error}'**
  String importFailed(String error);

  /// No description provided for @noTextGridOpen.
  ///
  /// In en, this message translates to:
  /// **'there is no TextGrid'**
  String get noTextGridOpen;

  /// No description provided for @recordingNotOpen.
  ///
  /// In en, this message translates to:
  /// **'the recording is not open'**
  String get recordingNotOpen;

  /// No description provided for @recordingFileMissing.
  ///
  /// In en, this message translates to:
  /// **'the audio file of this recording cannot be found'**
  String get recordingFileMissing;

  /// No description provided for @draftFoundTitle.
  ///
  /// In en, this message translates to:
  /// **'Recover unsaved changes?'**
  String get draftFoundTitle;

  /// No description provided for @draftFoundBody.
  ///
  /// In en, this message translates to:
  /// **'openphon was closed before the annotation of this recording was saved.'**
  String get draftFoundBody;

  /// No description provided for @recover.
  ///
  /// In en, this message translates to:
  /// **'Recover'**
  String get recover;

  /// No description provided for @textGridUnreadable.
  ///
  /// In en, this message translates to:
  /// **'The TextGrid of this recording could not be read: {error}'**
  String textGridUnreadable(String error);

  /// No description provided for @replaceUnreadableBody.
  ///
  /// In en, this message translates to:
  /// **'This recording has a TextGrid that openphon could not read. Saving another one overwrites it.'**
  String get replaceUnreadableBody;

  /// No description provided for @replaceTextGridTitle.
  ///
  /// In en, this message translates to:
  /// **'Replace current TextGrid?'**
  String get replaceTextGridTitle;

  /// No description provided for @replaceOnImportBody.
  ///
  /// In en, this message translates to:
  /// **'This recording already has annotations; importing replaces them (the previous file is overwritten).'**
  String get replaceOnImportBody;

  /// No description provided for @replaceOnNewBody.
  ///
  /// In en, this message translates to:
  /// **'This discards the current annotations (the file on disk is only overwritten when you save).'**
  String get replaceOnNewBody;

  /// No description provided for @longerTextGridTitle.
  ///
  /// In en, this message translates to:
  /// **'TextGrid longer than the recording'**
  String get longerTextGridTitle;

  /// No description provided for @longerTextGridBody.
  ///
  /// In en, this message translates to:
  /// **'The TextGrid ends at {grid} s and the recording at {recording} s. It may belong to another recording. Intervals that go past the end of the recording will not be measured.'**
  String longerTextGridBody(String grid, String recording);

  /// No description provided for @importAnyway.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get importAnyway;

  /// No description provided for @replace.
  ///
  /// In en, this message translates to:
  /// **'Replace'**
  String get replace;

  /// No description provided for @tapSpectrogramHint.
  ///
  /// In en, this message translates to:
  /// **'Tap the spectrogram to read values'**
  String get tapSpectrogramHint;

  /// No description provided for @unvoiced.
  ///
  /// In en, this message translates to:
  /// **'unvoiced'**
  String get unvoiced;

  /// No description provided for @readoutTime.
  ///
  /// In en, this message translates to:
  /// **'Cursor {time} s'**
  String readoutTime(String time);

  /// No description provided for @readoutCursor.
  ///
  /// In en, this message translates to:
  /// **'Cursor {time} s, {hz} Hz'**
  String readoutCursor(String time, String hz);

  /// No description provided for @readoutIntensity.
  ///
  /// In en, this message translates to:
  /// **'Intensity {value}'**
  String readoutIntensity(String value);

  /// No description provided for @waveformSemantics.
  ///
  /// In en, this message translates to:
  /// **'Waveform'**
  String get waveformSemantics;

  /// No description provided for @spectrogramSemantics.
  ///
  /// In en, this message translates to:
  /// **'Spectrogram. Tap to read values at a point.'**
  String get spectrogramSemantics;

  /// No description provided for @tierStripSemantics.
  ///
  /// In en, this message translates to:
  /// **'Annotation tiers: {tierNames}. Active tier: {activeName}. Tap a tier to select; double-tap a label to edit.'**
  String tierStripSemantics(String tierNames, String activeName);

  /// No description provided for @settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @appearance.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get appearance;

  /// No description provided for @themeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get themeSystem;

  /// No description provided for @themeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get themeDark;

  /// No description provided for @analysisSection.
  ///
  /// In en, this message translates to:
  /// **'Analysis'**
  String get analysisSection;

  /// No description provided for @defaultAnalysisSettings.
  ///
  /// In en, this message translates to:
  /// **'Default analysis settings'**
  String get defaultAnalysisSettings;

  /// No description provided for @usingBuiltInDefaults.
  ///
  /// In en, this message translates to:
  /// **'Using built-in defaults'**
  String get usingBuiltInDefaults;

  /// No description provided for @customizedDefaults.
  ///
  /// In en, this message translates to:
  /// **'Customized; applied to recordings without their own'**
  String get customizedDefaults;

  /// No description provided for @resetAnalysisDefaults.
  ///
  /// In en, this message translates to:
  /// **'Reset analysis defaults'**
  String get resetAnalysisDefaults;

  /// No description provided for @aboutOpenphon.
  ///
  /// In en, this message translates to:
  /// **'About openphon'**
  String get aboutOpenphon;

  /// No description provided for @aboutVersion.
  ///
  /// In en, this message translates to:
  /// **'{version} (pre-release)'**
  String aboutVersion(String version);

  /// No description provided for @aboutLegalese.
  ///
  /// In en, this message translates to:
  /// **'Apache-2.0. Analysis runs on this device. Recordings are shared only when you export them.\n\nIf you use openphon in research, please cite: Machado de Souza, E. openphon [Computer software]. University of Salamanca. https://doi.org/10.5281/zenodo.23100641'**
  String get aboutLegalese;

  /// No description provided for @sheetSpectrogram.
  ///
  /// In en, this message translates to:
  /// **'Spectrogram'**
  String get sheetSpectrogram;

  /// No description provided for @sheetPitch.
  ///
  /// In en, this message translates to:
  /// **'Pitch'**
  String get sheetPitch;

  /// No description provided for @sheetFormants.
  ///
  /// In en, this message translates to:
  /// **'Formants'**
  String get sheetFormants;

  /// No description provided for @sheetIntensity.
  ///
  /// In en, this message translates to:
  /// **'Intensity'**
  String get sheetIntensity;

  /// No description provided for @sheetTracks.
  ///
  /// In en, this message translates to:
  /// **'Tracks'**
  String get sheetTracks;

  /// No description provided for @layersTooltip.
  ///
  /// In en, this message translates to:
  /// **'Layers'**
  String get layersTooltip;

  /// No description provided for @recordingSection.
  ///
  /// In en, this message translates to:
  /// **'Recording'**
  String get recordingSection;

  /// No description provided for @recordingSampleRate.
  ///
  /// In en, this message translates to:
  /// **'Sample rate'**
  String get recordingSampleRate;

  /// No description provided for @autoGain.
  ///
  /// In en, this message translates to:
  /// **'Automatic gain control'**
  String get autoGain;

  /// No description provided for @echoCancel.
  ///
  /// In en, this message translates to:
  /// **'Echo cancellation'**
  String get echoCancel;

  /// No description provided for @noiseSuppress.
  ///
  /// In en, this message translates to:
  /// **'Noise suppression'**
  String get noiseSuppress;

  /// No description provided for @recordingDspHint.
  ///
  /// In en, this message translates to:
  /// **'Leave off for acoustic measurement'**
  String get recordingDspHint;

  /// No description provided for @presetAdultMale.
  ///
  /// In en, this message translates to:
  /// **'Adult male'**
  String get presetAdultMale;

  /// No description provided for @presetAdultFemale.
  ///
  /// In en, this message translates to:
  /// **'Adult female'**
  String get presetAdultFemale;

  /// No description provided for @presetChild.
  ///
  /// In en, this message translates to:
  /// **'Child'**
  String get presetChild;

  /// No description provided for @presetClassic.
  ///
  /// In en, this message translates to:
  /// **'Classic'**
  String get presetClassic;

  /// No description provided for @presetOkabeIto.
  ///
  /// In en, this message translates to:
  /// **'Okabe-Ito'**
  String get presetOkabeIto;

  /// No description provided for @presetHighVisibility.
  ///
  /// In en, this message translates to:
  /// **'High visibility'**
  String get presetHighVisibility;

  /// No description provided for @oneColorPerFormant.
  ///
  /// In en, this message translates to:
  /// **'One color per formant'**
  String get oneColorPerFormant;

  /// No description provided for @markSize.
  ///
  /// In en, this message translates to:
  /// **'Mark size'**
  String get markSize;

  /// No description provided for @colorOptionSemantics.
  ///
  /// In en, this message translates to:
  /// **'Color option for {track}: {color}'**
  String colorOptionSemantics(String track, String color);

  /// No description provided for @colorDarkBlue.
  ///
  /// In en, this message translates to:
  /// **'dark blue'**
  String get colorDarkBlue;

  /// No description provided for @colorRed.
  ///
  /// In en, this message translates to:
  /// **'red'**
  String get colorRed;

  /// No description provided for @colorOlive.
  ///
  /// In en, this message translates to:
  /// **'olive green'**
  String get colorOlive;

  /// No description provided for @colorBlue.
  ///
  /// In en, this message translates to:
  /// **'blue'**
  String get colorBlue;

  /// No description provided for @colorVermillion.
  ///
  /// In en, this message translates to:
  /// **'vermilion'**
  String get colorVermillion;

  /// No description provided for @colorOrange.
  ///
  /// In en, this message translates to:
  /// **'orange'**
  String get colorOrange;

  /// No description provided for @colorGreen.
  ///
  /// In en, this message translates to:
  /// **'green'**
  String get colorGreen;

  /// No description provided for @colorPink.
  ///
  /// In en, this message translates to:
  /// **'pink'**
  String get colorPink;

  /// No description provided for @minTimeStep.
  ///
  /// In en, this message translates to:
  /// **'Min time step'**
  String get minTimeStep;

  /// No description provided for @trackTimeStep.
  ///
  /// In en, this message translates to:
  /// **'Time step'**
  String get trackTimeStep;

  /// No description provided for @windowLength.
  ///
  /// In en, this message translates to:
  /// **'Window length'**
  String get windowLength;

  /// No description provided for @maxFrequency.
  ///
  /// In en, this message translates to:
  /// **'Max frequency'**
  String get maxFrequency;

  /// No description provided for @preEmphasisFrom.
  ///
  /// In en, this message translates to:
  /// **'Pre-emphasis from'**
  String get preEmphasisFrom;

  /// No description provided for @dynamicRange.
  ///
  /// In en, this message translates to:
  /// **'Dynamic range'**
  String get dynamicRange;

  /// No description provided for @floor.
  ///
  /// In en, this message translates to:
  /// **'Floor'**
  String get floor;

  /// No description provided for @ceiling.
  ///
  /// In en, this message translates to:
  /// **'Ceiling'**
  String get ceiling;

  /// No description provided for @formantCeiling.
  ///
  /// In en, this message translates to:
  /// **'Ceiling'**
  String get formantCeiling;

  /// No description provided for @count.
  ///
  /// In en, this message translates to:
  /// **'Count'**
  String get count;

  /// No description provided for @formantBandwidthFilter.
  ///
  /// In en, this message translates to:
  /// **'Discard formants with a bandwidth over {limit} Hz'**
  String formantBandwidthFilter(String limit);

  /// No description provided for @formantBandwidthFilterHint.
  ///
  /// In en, this message translates to:
  /// **'If F2 is discarded, F3 becomes F2. Praat keeps both.'**
  String get formantBandwidthFilterHint;

  /// No description provided for @minimumPitch.
  ///
  /// In en, this message translates to:
  /// **'Minimum pitch'**
  String get minimumPitch;

  /// No description provided for @resetToDefaults.
  ///
  /// In en, this message translates to:
  /// **'Reset to defaults'**
  String get resetToDefaults;

  /// No description provided for @apply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get apply;

  /// No description provided for @voiceReportTitle.
  ///
  /// In en, this message translates to:
  /// **'Voice report'**
  String get voiceReportTitle;

  /// No description provided for @voiceReportSelectionRange.
  ///
  /// In en, this message translates to:
  /// **'Selection {t0}–{t1} s'**
  String voiceReportSelectionRange(String t0, String t1);

  /// No description provided for @voiceReportWholeRange.
  ///
  /// In en, this message translates to:
  /// **'Whole recording, 0–{t1} s'**
  String voiceReportWholeRange(String t1);

  /// No description provided for @voiceReportPitchRange.
  ///
  /// In en, this message translates to:
  /// **'Pitch range {floor}–{ceiling} Hz'**
  String voiceReportPitchRange(String floor, String ceiling);

  /// No description provided for @medianF0Label.
  ///
  /// In en, this message translates to:
  /// **'Median F0'**
  String get medianF0Label;

  /// No description provided for @meanF0Label.
  ///
  /// In en, this message translates to:
  /// **'Mean F0'**
  String get meanF0Label;

  /// No description provided for @sdF0Label.
  ///
  /// In en, this message translates to:
  /// **'F0 SD'**
  String get sdF0Label;

  /// No description provided for @meanHnrLabel.
  ///
  /// In en, this message translates to:
  /// **'Mean HNR'**
  String get meanHnrLabel;

  /// No description provided for @jitterLocalLabel.
  ///
  /// In en, this message translates to:
  /// **'Jitter (local)'**
  String get jitterLocalLabel;

  /// No description provided for @shimmerLocalLabel.
  ///
  /// In en, this message translates to:
  /// **'Shimmer (local)'**
  String get shimmerLocalLabel;

  /// No description provided for @pulsePeriodsLabel.
  ///
  /// In en, this message translates to:
  /// **'Glottal periods'**
  String get pulsePeriodsLabel;

  /// No description provided for @voiceReportSparseHint.
  ///
  /// In en, this message translates to:
  /// **'Little steadily voiced material in this stretch; voice measures need a sustained voiced sound.'**
  String get voiceReportSparseHint;

  /// No description provided for @voiceReportFailed.
  ///
  /// In en, this message translates to:
  /// **'Voice report failed: {error}'**
  String voiceReportFailed(String error);

  /// No description provided for @reportCopied.
  ///
  /// In en, this message translates to:
  /// **'Report copied to clipboard'**
  String get reportCopied;

  /// No description provided for @saveSelectionWavTooltip.
  ///
  /// In en, this message translates to:
  /// **'Save selection as WAV'**
  String get saveSelectionWavTooltip;

  /// No description provided for @loopSelectionTooltip.
  ///
  /// In en, this message translates to:
  /// **'Loop selection'**
  String get loopSelectionTooltip;

  /// No description provided for @playbackRateTooltip.
  ///
  /// In en, this message translates to:
  /// **'Playback speed'**
  String get playbackRateTooltip;

  /// No description provided for @backupLibraryMenu.
  ///
  /// In en, this message translates to:
  /// **'Back up library…'**
  String get backupLibraryMenu;

  /// No description provided for @backupDone.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{Backed up 1 recording} other{Backed up {count} recordings}} in a restorable ZIP archive'**
  String backupDone(int count);

  /// No description provided for @libraryEmpty.
  ///
  /// In en, this message translates to:
  /// **'Library is empty'**
  String get libraryEmpty;

  /// No description provided for @selectionSaved.
  ///
  /// In en, this message translates to:
  /// **'Selection saved'**
  String get selectionSaved;

  /// No description provided for @copy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copy;

  /// No description provided for @close.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// No description provided for @tabView.
  ///
  /// In en, this message translates to:
  /// **'View'**
  String get tabView;

  /// No description provided for @tabAnnotate.
  ///
  /// In en, this message translates to:
  /// **'Annotate'**
  String get tabAnnotate;

  /// No description provided for @tabF0.
  ///
  /// In en, this message translates to:
  /// **'F0'**
  String get tabF0;

  /// No description provided for @tabMeasure.
  ///
  /// In en, this message translates to:
  /// **'Measure'**
  String get tabMeasure;

  /// No description provided for @toolZoomIn.
  ///
  /// In en, this message translates to:
  /// **'Zoom in'**
  String get toolZoomIn;

  /// No description provided for @toolShowAll.
  ///
  /// In en, this message translates to:
  /// **'Show all'**
  String get toolShowAll;

  /// No description provided for @toolBoundary.
  ///
  /// In en, this message translates to:
  /// **'Boundary'**
  String get toolBoundary;

  /// No description provided for @annotateHint.
  ///
  /// In en, this message translates to:
  /// **'To annotate, create or import a TextGrid.'**
  String get annotateHint;

  /// No description provided for @toolOctaveDown.
  ///
  /// In en, this message translates to:
  /// **'−1 octave'**
  String get toolOctaveDown;

  /// No description provided for @toolOctaveUp.
  ///
  /// In en, this message translates to:
  /// **'+1 octave'**
  String get toolOctaveUp;

  /// No description provided for @toolUnvoiced.
  ///
  /// In en, this message translates to:
  /// **'Unvoiced'**
  String get toolUnvoiced;

  /// No description provided for @toolVoiced.
  ///
  /// In en, this message translates to:
  /// **'Voiced'**
  String get toolVoiced;

  /// No description provided for @toolRevert.
  ///
  /// In en, this message translates to:
  /// **'Revert'**
  String get toolRevert;

  /// No description provided for @toolReport.
  ///
  /// In en, this message translates to:
  /// **'Report'**
  String get toolReport;

  /// No description provided for @toolExport.
  ///
  /// In en, this message translates to:
  /// **'Export'**
  String get toolExport;

  /// No description provided for @saveWavNeedsSelection.
  ///
  /// In en, this message translates to:
  /// **'To save a WAV, select a stretch.'**
  String get saveWavNeedsSelection;

  /// No description provided for @exportAndSaveWavNeeds.
  ///
  /// In en, this message translates to:
  /// **'Export needs a TextGrid; Save WAV, a selected stretch.'**
  String get exportAndSaveWavNeeds;

  /// No description provided for @exportNeedsTextGrid.
  ///
  /// In en, this message translates to:
  /// **'To export, create or import a TextGrid in Annotate.'**
  String get exportNeedsTextGrid;

  /// No description provided for @toolSaveWav.
  ///
  /// In en, this message translates to:
  /// **'Save WAV'**
  String get toolSaveWav;

  /// No description provided for @editPitchTooltip.
  ///
  /// In en, this message translates to:
  /// **'Edit F0'**
  String get editPitchTooltip;

  /// No description provided for @pitchEditHint.
  ///
  /// In en, this message translates to:
  /// **'Tap a candidate to choose it, or select a stretch.'**
  String get pitchEditHint;

  /// No description provided for @pitchEditHintZoom.
  ///
  /// In en, this message translates to:
  /// **'Spread two fingers to see candidates, or select a stretch.'**
  String get pitchEditHintZoom;

  /// No description provided for @pitchEditedFrames.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 edited frame} other{{count} edited frames}}'**
  String pitchEditedFrames(int count);

  /// No description provided for @octaveDownTooltip.
  ///
  /// In en, this message translates to:
  /// **'Octave down (selection)'**
  String get octaveDownTooltip;

  /// No description provided for @octaveUpTooltip.
  ///
  /// In en, this message translates to:
  /// **'Octave up (selection)'**
  String get octaveUpTooltip;

  /// No description provided for @unvoiceTooltip.
  ///
  /// In en, this message translates to:
  /// **'Set unvoiced (selection)'**
  String get unvoiceTooltip;

  /// No description provided for @voiceTooltip.
  ///
  /// In en, this message translates to:
  /// **'Set voiced (selection)'**
  String get voiceTooltip;

  /// No description provided for @revertPitchTooltip.
  ///
  /// In en, this message translates to:
  /// **'Revert to automatic (selection)'**
  String get revertPitchTooltip;

  /// No description provided for @pitchEditsOtherSettings.
  ///
  /// In en, this message translates to:
  /// **'Pitch edits were made at time step {step} s, floor {floor} Hz, ceiling {ceiling} Hz. Restore those settings to use them, or discard them.'**
  String pitchEditsOtherSettings(String step, String floor, String ceiling);

  /// No description provided for @pitchEditsUnreadable.
  ///
  /// In en, this message translates to:
  /// **'The pitch edits file could not be read: {error}'**
  String pitchEditsUnreadable(String error);

  /// No description provided for @pitchEditsSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Pitch edits could not be saved: {error}'**
  String pitchEditsSaveFailed(String error);

  /// No description provided for @discardPitchEdits.
  ///
  /// In en, this message translates to:
  /// **'Discard edits'**
  String get discardPitchEdits;

  /// No description provided for @discardPitchEditsTitle.
  ///
  /// In en, this message translates to:
  /// **'Discard pitch edits?'**
  String get discardPitchEditsTitle;

  /// No description provided for @discardPitchEditsBody.
  ///
  /// In en, this message translates to:
  /// **'The stored corrections for this recording will be deleted.'**
  String get discardPitchEditsBody;

  /// No description provided for @analysisIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Measurements are unavailable until all analyses finish.'**
  String get analysisIncomplete;

  /// No description provided for @analysisFailed.
  ///
  /// In en, this message translates to:
  /// **'Analysis failed: {error}'**
  String analysisFailed(String error);

  /// No description provided for @analysisSettingsSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Analysis settings could not be saved: {error}'**
  String analysisSettingsSaveFailed(String error);

  /// No description provided for @analysisSettingsReadFailed.
  ///
  /// In en, this message translates to:
  /// **'Saved analysis settings could not be read: {error}'**
  String analysisSettingsReadFailed(String error);

  /// No description provided for @almostSilentNotice.
  ///
  /// In en, this message translates to:
  /// **'Almost silent recording: the spectrogram exaggerates the noise and formants are not shown.'**
  String get almostSilentNotice;

  /// No description provided for @analysisPitchBlocked.
  ///
  /// In en, this message translates to:
  /// **'Resolve the saved pitch corrections before exporting measurements.'**
  String get analysisPitchBlocked;

  /// No description provided for @enterNumber.
  ///
  /// In en, this message translates to:
  /// **'Enter a number'**
  String get enterNumber;

  /// No description provided for @valueRange.
  ///
  /// In en, this message translates to:
  /// **'{low} to {high}'**
  String valueRange(String low, String high);

  /// No description provided for @annotationsChanged.
  ///
  /// In en, this message translates to:
  /// **'The annotation changed while it was being saved.'**
  String get annotationsChanged;

  /// No description provided for @invalidPitchRange.
  ///
  /// In en, this message translates to:
  /// **'Pitch ceiling must be greater than pitch floor.'**
  String get invalidPitchRange;

  /// No description provided for @restorePitchSettings.
  ///
  /// In en, this message translates to:
  /// **'Restore pitch settings'**
  String get restorePitchSettings;

  /// No description provided for @batchTierTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose an interval tier'**
  String get batchTierTitle;

  /// No description provided for @batchTierBody.
  ///
  /// In en, this message translates to:
  /// **'Measure this tier name across the library using each recording’s saved analysis settings. Recordings without exactly one matching tier will be listed as excluded.'**
  String get batchTierBody;

  /// No description provided for @measureLibraryAction.
  ///
  /// In en, this message translates to:
  /// **'Measure library'**
  String get measureLibraryAction;

  /// No description provided for @batchNoTextGrid.
  ///
  /// In en, this message translates to:
  /// **'No saved TextGrid'**
  String get batchNoTextGrid;

  /// No description provided for @batchMissingTier.
  ///
  /// In en, this message translates to:
  /// **'No interval tier named “{tier}”'**
  String batchMissingTier(String tier);

  /// No description provided for @batchAmbiguousTier.
  ///
  /// In en, this message translates to:
  /// **'More than one interval tier named “{tier}”'**
  String batchAmbiguousTier(String tier);

  /// No description provided for @batchFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not be measured: {error}'**
  String batchFailed(String error);

  /// No description provided for @batchExportReportTitle.
  ///
  /// In en, this message translates to:
  /// **'Library measurement report'**
  String get batchExportReportTitle;

  /// No description provided for @batchExportReportBody.
  ///
  /// In en, this message translates to:
  /// **'{rows, plural, one{1 row} other{{rows} rows}} from {files, plural, one{1 recording} other{{files} recordings}}; {excluded, plural, one{1 recording} other{{excluded} recordings}} excluded. Export includes a JSON record of the settings, source checksums and every exclusion.'**
  String batchExportReportBody(int rows, int files, int excluded);

  /// No description provided for @exportResults.
  ///
  /// In en, this message translates to:
  /// **'Export results'**
  String get exportResults;

  /// No description provided for @restoreLibraryMenu.
  ///
  /// In en, this message translates to:
  /// **'Restore library backup…'**
  String get restoreLibraryMenu;

  /// No description provided for @preparingLibraryBackup.
  ///
  /// In en, this message translates to:
  /// **'Preparing library backup…'**
  String get preparingLibraryBackup;

  /// No description provided for @preparingLibraryMeasurements.
  ///
  /// In en, this message translates to:
  /// **'Preparing library measurements…'**
  String get preparingLibraryMeasurements;

  /// No description provided for @validatingLibraryBackup.
  ///
  /// In en, this message translates to:
  /// **'Validating every backup file…'**
  String get validatingLibraryBackup;

  /// No description provided for @restoringLibraryBackup.
  ///
  /// In en, this message translates to:
  /// **'Restoring recordings…'**
  String get restoringLibraryBackup;

  /// No description provided for @selectOneBackup.
  ///
  /// In en, this message translates to:
  /// **'Select one openphon ZIP backup at a time.'**
  String get selectOneBackup;

  /// No description provided for @errorNoSpace.
  ///
  /// In en, this message translates to:
  /// **'There is not enough free space.'**
  String get errorNoSpace;

  /// No description provided for @errorNotBackup.
  ///
  /// In en, this message translates to:
  /// **'The file is not an openphon backup, or it is incomplete.'**
  String get errorNotBackup;

  /// No description provided for @errorNewerBackup.
  ///
  /// In en, this message translates to:
  /// **'The backup was made with a later version of openphon.'**
  String get errorNewerBackup;

  /// No description provided for @errorDamagedBackup.
  ///
  /// In en, this message translates to:
  /// **'The backup is damaged. Nothing has been restored.'**
  String get errorDamagedBackup;

  /// No description provided for @restoreRepeatedTitle.
  ///
  /// In en, this message translates to:
  /// **'Some recordings are already in the library'**
  String get restoreRepeatedTitle;

  /// No description provided for @restoreRepeatedBody.
  ///
  /// In en, this message translates to:
  /// **'Recordings in the backup: {total}. Already in the library, with the same audio: {repeated}. If you restore all of them, these will appear twice.'**
  String restoreRepeatedBody(int total, int repeated);

  /// No description provided for @restoreMissing.
  ///
  /// In en, this message translates to:
  /// **'Only the missing ones'**
  String get restoreMissing;

  /// No description provided for @restoreAll.
  ///
  /// In en, this message translates to:
  /// **'Restore all'**
  String get restoreAll;

  /// No description provided for @restoreDone.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{Restored 1 recording.} other{Restored {count} recordings.}} Existing recordings were retained.'**
  String restoreDone(int count);

  /// No description provided for @restoreFailed.
  ///
  /// In en, this message translates to:
  /// **'Restore failed: {error}'**
  String restoreFailed(String error);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'es'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'es':
      return AppLocalizationsEs();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
