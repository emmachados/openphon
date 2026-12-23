// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'openphon';

  @override
  String get startupFailed => 'openphon could not start. Please retry.';

  @override
  String get retry => 'Retry';

  @override
  String get record => 'Record';

  @override
  String get recordingPaused => 'Paused, stop';

  @override
  String get stop => 'Stop';

  @override
  String stopElapsed(String elapsed) {
    return 'Stop  $elapsed';
  }

  @override
  String defaultRecordingName(String stamp) {
    return 'Recording $stamp';
  }

  @override
  String recordingFailed(String error) {
    return 'Recording failed: $error';
  }

  @override
  String get microphonePermissionDenied => 'Microphone permission denied';

  @override
  String get openSystemSettings => 'System settings';

  @override
  String get noRecordingsYet => 'No recordings yet';

  @override
  String get tapRecordHint => 'Tap Record to capture audio for analysis.';

  @override
  String get selectRecordingHint => 'Select a recording to analyze';

  @override
  String coreVersion(String version) {
    return 'core $version';
  }

  @override
  String get recordingNotification => 'Recording';

  @override
  String get recordingPausedNotification => 'Recording paused';

  @override
  String get recordingInterrupted =>
      'A call or another app has interrupted the recording. What was recorded until then is kept.';

  @override
  String get recordingInProgress =>
      'A recording is running. Stop it before leaving.';

  @override
  String get recordingStoppedTitle => 'The recording has stopped';

  @override
  String recordingStoppedSaved(String error) {
    return 'The recorder failed. What was recorded until then is in the library.\n\n$error';
  }

  @override
  String recordingStoppedKept(String error) {
    return 'The recorder failed. What was recorded until then is on this device, but it could not be added to the library. It will be added the next time openphon is opened.\n\n$error';
  }

  @override
  String recordingStoppedLost(String error) {
    return 'The recorder failed before any audio was stored.\n\n$error';
  }

  @override
  String recordingTooLong(int minutes) {
    return 'openphon can only analyze recordings of up to $minutes min. This one is still being saved and can be exported.';
  }

  @override
  String recoveredTakes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count recordings that had not been stored in the library have been recovered.',
      one:
          '1 recording that had not been stored in the library has been recovered.',
    );
    return '$_temp0';
  }

  @override
  String recoveredTakeName(String stamp) {
    return 'Recovered recording $stamp';
  }

  @override
  String libraryUnreadable(String error) {
    return 'The library could not be read. The recordings are still on this device.\n\n$error';
  }

  @override
  String get backupIncompleteTitle => 'Some recordings are not in the backup';

  @override
  String backupIncompleteBody(String names) {
    return 'These could not be read:\n\n$names';
  }

  @override
  String get backupUnsavedTitle => 'Unsaved changes are not in the backup';

  @override
  String backupUnsavedBody(String names) {
    return 'The unsaved annotation changes of these recordings are not in the backup. To recover them, open each recording:\n\n$names';
  }

  @override
  String get backupAudio => 'audio';

  @override
  String get backupPitchEdits => 'F0 corrections';

  @override
  String get backupSettings => 'analysis settings';

  @override
  String get backupNothingReadable => 'None of the recordings could be read.';

  @override
  String get backupFileType => 'openphon backup';

  @override
  String get continueAction => 'Continue';

  @override
  String get inputClipping => 'Clipping';

  @override
  String withUnsavedChanges(String name) {
    return '$name, unsaved changes';
  }

  @override
  String get inputLevel => 'Input level';

  @override
  String inputLevelValue(String db) {
    return '$db dBFS';
  }

  @override
  String get searchRecordings => 'Search recordings';

  @override
  String get clearSearch => 'Clear search';

  @override
  String noSearchResults(String query) {
    return 'No recording name contains “$query”';
  }

  @override
  String get channelsMono => 'mono';

  @override
  String get channelsStereo => 'stereo';

  @override
  String channelsMany(int count) {
    return '$count channels';
  }

  @override
  String qualityClipped(String percent) {
    return '$percent% clipped';
  }

  @override
  String get qualitySilent => 'almost silent';

  @override
  String qualitySnr(int db) {
    return 'SNR ~$db dB';
  }

  @override
  String get importAudioTooltip => 'Import audio';

  @override
  String get textGridBadge => 'Has TextGrid';

  @override
  String importResultOk(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Imported $count files',
      one: 'Imported 1 file',
    );
    return '$_temp0';
  }

  @override
  String get importReportTitle => 'Import report';

  @override
  String get notImported => 'Not imported:';

  @override
  String wavCutShort(String actual, String declared) {
    return 'The file is incomplete: it holds $actual s of the $declared s in its header.';
  }

  @override
  String get errorWav => 'The file is not a valid WAV.';

  @override
  String get errorWavFormat =>
      'Supported formats: 16-, 24- or 32-bit PCM WAV and 32-bit float WAV.';

  @override
  String errorTooLong(String minutes, String limit) {
    return 'It lasts $minutes min. openphon can open up to $limit min at this sample rate.';
  }

  @override
  String get errorTextGrid => 'The file is not a valid TextGrid.';

  @override
  String get recordingActions => 'Recording actions';

  @override
  String get exportPairMenu => 'Export WAV + TextGrid…';

  @override
  String get delete => 'Delete';

  @override
  String get rename => 'Rename';

  @override
  String get renameRecordingTitle => 'Rename recording';

  @override
  String deleteRecordingTitle(String name) {
    return 'Delete \"$name\"?';
  }

  @override
  String get deleteRecordingBody =>
      'The audio file, its TextGrid annotations and its F0 corrections are removed permanently.';

  @override
  String get cancel => 'Cancel';

  @override
  String get save => 'Save';

  @override
  String get discard => 'Discard';

  @override
  String get unsavedAnnotationsTitle => 'Save annotation changes?';

  @override
  String get unsavedAnnotationsBody =>
      'This recording has unsaved TextGrid edits. Save them before leaving, or discard the changes.';

  @override
  String get overwriteTitle => 'Overwrite existing files?';

  @override
  String overwriteBody(String stem) {
    return '\"$stem\" already exists in that folder.';
  }

  @override
  String get overwrite => 'Overwrite';

  @override
  String exportedPair(String stem) {
    return 'Exported $stem.wav + $stem.TextGrid';
  }

  @override
  String exportedWavOnly(String stem) {
    return 'Exported $stem.wav (no TextGrid)';
  }

  @override
  String exportFailed(String error) {
    return 'Export failed: $error';
  }

  @override
  String get exportSave => 'Save to this device…';

  @override
  String get exportShare => 'Share…';

  @override
  String filesSaved(int count, String names) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Files saved: $names',
      one: 'File saved: $names',
    );
    return '$_temp0';
  }

  @override
  String couldNotOpenRecording(String error) {
    return 'Could not open recording:\n$error';
  }

  @override
  String get play => 'Play';

  @override
  String get pause => 'Pause';

  @override
  String get playSelection => 'Play selection';

  @override
  String selectionSpan(String span) {
    return 'Selection $span s';
  }

  @override
  String get zoomToSelection => 'Zoom to selection';

  @override
  String get zoomToFit => 'Show the whole recording';

  @override
  String get analysisSettingsTooltip => 'Analysis settings';

  @override
  String get clearSelection => 'Clear selection';

  @override
  String get undoTooltip => 'Undo';

  @override
  String get redoTooltip => 'Redo';

  @override
  String get insertBoundaryTooltip => 'Insert boundary at cursor';

  @override
  String get deleteBoundaryTooltip => 'Delete selected boundary';

  @override
  String get keyEnter => 'Enter';

  @override
  String get keyDelete => 'Del';

  @override
  String get textGridMenu => 'TextGrid';

  @override
  String get saveTextGridMenu => 'Save TextGrid';

  @override
  String get exportTextGridMenu => 'Export TextGrid…';

  @override
  String get newTextGridMenu => 'New TextGrid';

  @override
  String get exportMeasurementsMenu => 'Export measurements…';

  @override
  String get noIntervalTier => 'No interval tier to measure';

  @override
  String get noLabelledIntervals => 'No labelled intervals on the tier';

  @override
  String intervalsPastEnd(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count intervals that go past the end of the recording were not measured.',
      one:
          '1 interval that goes past the end of the recording was not measured.',
    );
    return '$_temp0';
  }

  @override
  String measurementsExported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Exported measurements for $count intervals',
      one: 'Exported measurements for 1 interval',
    );
    return '$_temp0';
  }

  @override
  String get exportLibraryMeasurements => 'Export measurements (library)';

  @override
  String measuringProgress(int done, int total) {
    return 'Measuring $done/$total…';
  }

  @override
  String libraryMeasurementsExported(int count, int files) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count rows',
      one: '1 row',
    );
    String _temp1 = intl.Intl.pluralLogic(
      files,
      locale: localeName,
      other: '$files recordings',
      one: '1 recording',
    );
    return 'Exported $_temp0 from $_temp1';
  }

  @override
  String get importTextGridMenu => 'Import TextGrid…';

  @override
  String get textGridSaved => 'TextGrid saved';

  @override
  String get textGridExported => 'TextGrid exported';

  @override
  String get textGridImported => 'TextGrid imported';

  @override
  String saveFailed(String error) {
    return 'Save failed: $error';
  }

  @override
  String importFailed(String error) {
    return 'Import failed: $error';
  }

  @override
  String get noTextGridOpen => 'there is no TextGrid';

  @override
  String get recordingNotOpen => 'the recording is not open';

  @override
  String get recordingFileMissing =>
      'the audio file of this recording cannot be found';

  @override
  String get draftFoundTitle => 'Recover unsaved changes?';

  @override
  String get draftFoundBody =>
      'openphon was closed before the annotation of this recording was saved.';

  @override
  String get recover => 'Recover';

  @override
  String textGridUnreadable(String error) {
    return 'The TextGrid of this recording could not be read: $error';
  }

  @override
  String get replaceUnreadableBody =>
      'This recording has a TextGrid that openphon could not read. Saving another one overwrites it.';

  @override
  String get replaceTextGridTitle => 'Replace current TextGrid?';

  @override
  String get replaceOnImportBody =>
      'This recording already has annotations; importing replaces them (the previous file is overwritten).';

  @override
  String get replaceOnNewBody =>
      'This discards the current annotations (the file on disk is only overwritten when you save).';

  @override
  String get longerTextGridTitle => 'TextGrid longer than the recording';

  @override
  String longerTextGridBody(String grid, String recording) {
    return 'The TextGrid ends at $grid s and the recording at $recording s. It may belong to another recording. Intervals that go past the end of the recording will not be measured.';
  }

  @override
  String get importAnyway => 'Import';

  @override
  String get replace => 'Replace';

  @override
  String get tapSpectrogramHint => 'Tap the spectrogram to read values';

  @override
  String get unvoiced => 'unvoiced';

  @override
  String readoutTime(String time) {
    return 'Cursor $time s';
  }

  @override
  String readoutCursor(String time, String hz) {
    return 'Cursor $time s, $hz Hz';
  }

  @override
  String readoutIntensity(String value) {
    return 'Intensity $value';
  }

  @override
  String get waveformSemantics => 'Waveform';

  @override
  String get spectrogramSemantics =>
      'Spectrogram. Tap to read values at a point.';

  @override
  String tierStripSemantics(String tierNames, String activeName) {
    return 'Annotation tiers: $tierNames. Active tier: $activeName. Tap a tier to select; double-tap a label to edit.';
  }

  @override
  String get settings => 'Settings';

  @override
  String get language => 'Language';

  @override
  String get appearance => 'Appearance';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get analysisSection => 'Analysis';

  @override
  String get defaultAnalysisSettings => 'Default analysis settings';

  @override
  String get usingBuiltInDefaults => 'Using built-in defaults';

  @override
  String get customizedDefaults =>
      'Customized; applied to recordings without their own';

  @override
  String get resetAnalysisDefaults => 'Reset analysis defaults';

  @override
  String get aboutOpenphon => 'About openphon';

  @override
  String aboutVersion(String version) {
    return '$version (pre-release)';
  }

  @override
  String get aboutLegalese =>
      'Apache-2.0. Analysis runs on this device. Recordings are shared only when you export them.\n\nIf you use openphon in research, please cite: Machado de Souza, E. openphon [Computer software]. University of Salamanca. https://doi.org/10.5281/zenodo.23100641';

  @override
  String get sheetSpectrogram => 'Spectrogram';

  @override
  String get sheetPitch => 'Pitch';

  @override
  String get sheetFormants => 'Formants';

  @override
  String get sheetIntensity => 'Intensity';

  @override
  String get sheetTracks => 'Tracks';

  @override
  String get layersTooltip => 'Layers';

  @override
  String get recordingSection => 'Recording';

  @override
  String get recordingSampleRate => 'Sample rate';

  @override
  String get autoGain => 'Automatic gain control';

  @override
  String get echoCancel => 'Echo cancellation';

  @override
  String get noiseSuppress => 'Noise suppression';

  @override
  String get recordingDspHint => 'Leave off for acoustic measurement';

  @override
  String get presetAdultMale => 'Adult male';

  @override
  String get presetAdultFemale => 'Adult female';

  @override
  String get presetChild => 'Child';

  @override
  String get presetClassic => 'Classic';

  @override
  String get presetOkabeIto => 'Okabe-Ito';

  @override
  String get presetHighVisibility => 'High visibility';

  @override
  String get oneColorPerFormant => 'One color per formant';

  @override
  String get markSize => 'Mark size';

  @override
  String colorOptionSemantics(String track, String color) {
    return 'Color option for $track: $color';
  }

  @override
  String get colorDarkBlue => 'dark blue';

  @override
  String get colorRed => 'red';

  @override
  String get colorOlive => 'olive green';

  @override
  String get colorBlue => 'blue';

  @override
  String get colorVermillion => 'vermilion';

  @override
  String get colorOrange => 'orange';

  @override
  String get colorGreen => 'green';

  @override
  String get colorPink => 'pink';

  @override
  String get minTimeStep => 'Min time step';

  @override
  String get trackTimeStep => 'Time step';

  @override
  String get windowLength => 'Window length';

  @override
  String get maxFrequency => 'Max frequency';

  @override
  String get preEmphasisFrom => 'Pre-emphasis from';

  @override
  String get dynamicRange => 'Dynamic range';

  @override
  String get floor => 'Floor';

  @override
  String get ceiling => 'Ceiling';

  @override
  String get formantCeiling => 'Ceiling';

  @override
  String get count => 'Count';

  @override
  String formantBandwidthFilter(String limit) {
    return 'Discard formants with a bandwidth over $limit Hz';
  }

  @override
  String get formantBandwidthFilterHint =>
      'If F2 is discarded, F3 becomes F2. Praat keeps both.';

  @override
  String get minimumPitch => 'Minimum pitch';

  @override
  String get resetToDefaults => 'Reset to defaults';

  @override
  String get apply => 'Apply';

  @override
  String get voiceReportTitle => 'Voice report';

  @override
  String voiceReportSelectionRange(String t0, String t1) {
    return 'Selection $t0–$t1 s';
  }

  @override
  String voiceReportWholeRange(String t1) {
    return 'Whole recording, 0–$t1 s';
  }

  @override
  String voiceReportPitchRange(String floor, String ceiling) {
    return 'Pitch range $floor–$ceiling Hz';
  }

  @override
  String get medianF0Label => 'Median F0';

  @override
  String get meanF0Label => 'Mean F0';

  @override
  String get sdF0Label => 'F0 SD';

  @override
  String get meanHnrLabel => 'Mean HNR';

  @override
  String get jitterLocalLabel => 'Jitter (local)';

  @override
  String get shimmerLocalLabel => 'Shimmer (local)';

  @override
  String get pulsePeriodsLabel => 'Glottal periods';

  @override
  String get voiceReportSparseHint =>
      'Little steadily voiced material in this stretch; voice measures need a sustained voiced sound.';

  @override
  String voiceReportFailed(String error) {
    return 'Voice report failed: $error';
  }

  @override
  String get reportCopied => 'Report copied to clipboard';

  @override
  String get saveSelectionWavTooltip => 'Save selection as WAV';

  @override
  String get loopSelectionTooltip => 'Loop selection';

  @override
  String get playbackRateTooltip => 'Playback speed';

  @override
  String get backupLibraryMenu => 'Back up library…';

  @override
  String backupDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Backed up $count recordings',
      one: 'Backed up 1 recording',
    );
    return '$_temp0 in a restorable ZIP archive';
  }

  @override
  String get libraryEmpty => 'Library is empty';

  @override
  String get selectionSaved => 'Selection saved';

  @override
  String get copy => 'Copy';

  @override
  String get close => 'Close';

  @override
  String get tabView => 'View';

  @override
  String get tabAnnotate => 'Annotate';

  @override
  String get tabF0 => 'F0';

  @override
  String get tabMeasure => 'Measure';

  @override
  String get toolZoomIn => 'Zoom in';

  @override
  String get toolShowAll => 'Show all';

  @override
  String get toolBoundary => 'Boundary';

  @override
  String get annotateHint => 'To annotate, create or import a TextGrid.';

  @override
  String get toolOctaveDown => '−1 octave';

  @override
  String get toolOctaveUp => '+1 octave';

  @override
  String get toolUnvoiced => 'Unvoiced';

  @override
  String get toolVoiced => 'Voiced';

  @override
  String get toolRevert => 'Revert';

  @override
  String get toolReport => 'Report';

  @override
  String get toolExport => 'Export';

  @override
  String get saveWavNeedsSelection => 'To save a WAV, select a stretch.';

  @override
  String get exportAndSaveWavNeeds =>
      'Export needs a TextGrid; Save WAV, a selected stretch.';

  @override
  String get exportNeedsTextGrid =>
      'To export, create or import a TextGrid in Annotate.';

  @override
  String get toolSaveWav => 'Save WAV';

  @override
  String get editPitchTooltip => 'Edit F0';

  @override
  String get pitchEditHint =>
      'Tap a candidate to choose it, or select a stretch.';

  @override
  String get pitchEditHintZoom =>
      'Spread two fingers to see candidates, or select a stretch.';

  @override
  String pitchEditedFrames(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count edited frames',
      one: '1 edited frame',
    );
    return '$_temp0';
  }

  @override
  String get octaveDownTooltip => 'Octave down (selection)';

  @override
  String get octaveUpTooltip => 'Octave up (selection)';

  @override
  String get unvoiceTooltip => 'Set unvoiced (selection)';

  @override
  String get voiceTooltip => 'Set voiced (selection)';

  @override
  String get revertPitchTooltip => 'Revert to automatic (selection)';

  @override
  String pitchEditsOtherSettings(String step, String floor, String ceiling) {
    return 'Pitch edits were made at time step $step s, floor $floor Hz, ceiling $ceiling Hz. Restore those settings to use them, or discard them.';
  }

  @override
  String pitchEditsUnreadable(String error) {
    return 'The pitch edits file could not be read: $error';
  }

  @override
  String pitchEditsSaveFailed(String error) {
    return 'Pitch edits could not be saved: $error';
  }

  @override
  String get discardPitchEdits => 'Discard edits';

  @override
  String get discardPitchEditsTitle => 'Discard pitch edits?';

  @override
  String get discardPitchEditsBody =>
      'The stored corrections for this recording will be deleted.';

  @override
  String get analysisIncomplete =>
      'Measurements are unavailable until all analyses finish.';

  @override
  String analysisFailed(String error) {
    return 'Analysis failed: $error';
  }

  @override
  String analysisSettingsSaveFailed(String error) {
    return 'Analysis settings could not be saved: $error';
  }

  @override
  String analysisSettingsReadFailed(String error) {
    return 'Saved analysis settings could not be read: $error';
  }

  @override
  String get almostSilentNotice =>
      'Almost silent recording: the spectrogram exaggerates the noise and formants are not shown.';

  @override
  String get analysisPitchBlocked =>
      'Resolve the saved pitch corrections before exporting measurements.';

  @override
  String get enterNumber => 'Enter a number';

  @override
  String valueRange(String low, String high) {
    return '$low to $high';
  }

  @override
  String get annotationsChanged =>
      'The annotation changed while it was being saved.';

  @override
  String get invalidPitchRange =>
      'Pitch ceiling must be greater than pitch floor.';

  @override
  String get restorePitchSettings => 'Restore pitch settings';

  @override
  String get batchTierTitle => 'Choose an interval tier';

  @override
  String get batchTierBody =>
      'Measure this tier name across the library using each recording’s saved analysis settings. Recordings without exactly one matching tier will be listed as excluded.';

  @override
  String get measureLibraryAction => 'Measure library';

  @override
  String get batchNoTextGrid => 'No saved TextGrid';

  @override
  String batchMissingTier(String tier) {
    return 'No interval tier named “$tier”';
  }

  @override
  String batchAmbiguousTier(String tier) {
    return 'More than one interval tier named “$tier”';
  }

  @override
  String batchFailed(String error) {
    return 'Could not be measured: $error';
  }

  @override
  String get batchExportReportTitle => 'Library measurement report';

  @override
  String batchExportReportBody(int rows, int files, int excluded) {
    String _temp0 = intl.Intl.pluralLogic(
      rows,
      locale: localeName,
      other: '$rows rows',
      one: '1 row',
    );
    String _temp1 = intl.Intl.pluralLogic(
      files,
      locale: localeName,
      other: '$files recordings',
      one: '1 recording',
    );
    String _temp2 = intl.Intl.pluralLogic(
      excluded,
      locale: localeName,
      other: '$excluded recordings',
      one: '1 recording',
    );
    return '$_temp0 from $_temp1; $_temp2 excluded. Export includes a JSON record of the settings, source checksums and every exclusion.';
  }

  @override
  String get exportResults => 'Export results';

  @override
  String get restoreLibraryMenu => 'Restore library backup…';

  @override
  String get preparingLibraryBackup => 'Preparing library backup…';

  @override
  String get preparingLibraryMeasurements => 'Preparing library measurements…';

  @override
  String get validatingLibraryBackup => 'Validating every backup file…';

  @override
  String get restoringLibraryBackup => 'Restoring recordings…';

  @override
  String get selectOneBackup => 'Select one openphon ZIP backup at a time.';

  @override
  String get errorNoSpace => 'There is not enough free space.';

  @override
  String get errorNotBackup =>
      'The file is not an openphon backup, or it is incomplete.';

  @override
  String get errorNewerBackup =>
      'The backup was made with a later version of openphon.';

  @override
  String get errorDamagedBackup =>
      'The backup is damaged. Nothing has been restored.';

  @override
  String get restoreRepeatedTitle =>
      'Some recordings are already in the library';

  @override
  String restoreRepeatedBody(int total, int repeated) {
    return 'Recordings in the backup: $total. Already in the library, with the same audio: $repeated. If you restore all of them, these will appear twice.';
  }

  @override
  String get restoreMissing => 'Only the missing ones';

  @override
  String get restoreAll => 'Restore all';

  @override
  String restoreDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Restored $count recordings.',
      one: 'Restored 1 recording.',
    );
    return '$_temp0 Existing recordings were retained.';
  }

  @override
  String restoreFailed(String error) {
    return 'Restore failed: $error';
  }
}
