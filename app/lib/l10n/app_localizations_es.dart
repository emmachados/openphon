// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Spanish Castilian (`es`).
class AppLocalizationsEs extends AppLocalizations {
  AppLocalizationsEs([String locale = 'es']) : super(locale);

  @override
  String get appTitle => 'openphon';

  @override
  String get startupFailed =>
      'No se ha podido iniciar openphon. Inténtelo de nuevo.';

  @override
  String get retry => 'Reintentar';

  @override
  String get record => 'Grabar';

  @override
  String get recordingPaused => 'Detener (en pausa)';

  @override
  String get stop => 'Detener';

  @override
  String stopElapsed(String elapsed) {
    return 'Detener  $elapsed';
  }

  @override
  String defaultRecordingName(String stamp) {
    return 'Grabación $stamp';
  }

  @override
  String recordingFailed(String error) {
    return 'Error al grabar: $error';
  }

  @override
  String get microphonePermissionDenied =>
      'openphon no tiene permiso para usar el micrófono';

  @override
  String get openSystemSettings => 'Ajustes del sistema';

  @override
  String get noRecordingsYet => 'Todavía no hay grabaciones';

  @override
  String get tapRecordHint => 'Toque «Grabar» para hacer la primera.';

  @override
  String get selectRecordingHint => 'Seleccione una grabación para analizarla';

  @override
  String coreVersion(String version) {
    return 'Motor de análisis $version';
  }

  @override
  String get recordingNotification => 'Grabando';

  @override
  String get recordingPausedNotification => 'Grabación en pausa';

  @override
  String get recordingInterrupted =>
      'Una llamada u otra aplicación ha interrumpido la grabación. Lo grabado hasta entonces se conserva.';

  @override
  String get recordingInProgress =>
      'Hay una grabación en marcha. Deténgala antes de salir.';

  @override
  String get recordingStoppedTitle => 'La grabación se ha detenido';

  @override
  String recordingStoppedSaved(String error) {
    return 'La grabadora ha fallado. Lo grabado hasta ese momento está en la biblioteca.\n\n$error';
  }

  @override
  String recordingStoppedKept(String error) {
    return 'La grabadora ha fallado. Lo grabado hasta ese momento está en este dispositivo, pero no se ha podido añadir a la biblioteca. Se añadirá la próxima vez que se abra openphon.\n\n$error';
  }

  @override
  String recordingStoppedLost(String error) {
    return 'La grabadora ha fallado antes de guardar audio.\n\n$error';
  }

  @override
  String recordingTooLong(int minutes) {
    return 'openphon solo puede analizar grabaciones de hasta $minutes min. Esta se sigue guardando y se podrá exportar.';
  }

  @override
  String recoveredTakes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'Se han recuperado $count grabaciones que no habían llegado a la biblioteca.',
      one: 'Se ha recuperado 1 grabación que no había llegado a la biblioteca.',
    );
    return '$_temp0';
  }

  @override
  String recoveredTakeName(String stamp) {
    return 'Grabación recuperada $stamp';
  }

  @override
  String libraryUnreadable(String error) {
    return 'No se ha podido leer la biblioteca. Las grabaciones siguen en este dispositivo.\n\n$error';
  }

  @override
  String get backupIncompleteTitle =>
      'Faltan grabaciones en la copia de seguridad';

  @override
  String backupIncompleteBody(String names) {
    return 'Estas no se han podido leer:\n\n$names';
  }

  @override
  String get backupUnsavedTitle =>
      'Faltan cambios sin guardar en la copia de seguridad';

  @override
  String backupUnsavedBody(String names) {
    return 'Los cambios sin guardar en la anotación de estas grabaciones no están en la copia de seguridad. Para recuperarlos, abra cada grabación:\n\n$names';
  }

  @override
  String get backupAudio => 'audio';

  @override
  String get backupPitchEdits => 'correcciones de F0';

  @override
  String get backupSettings => 'ajustes de análisis';

  @override
  String get backupNothingReadable => 'No se ha podido leer ninguna grabación.';

  @override
  String get backupFileType => 'Copia de seguridad de openphon';

  @override
  String get continueAction => 'Continuar';

  @override
  String get inputClipping => 'Saturación';

  @override
  String withUnsavedChanges(String name) {
    return '$name, cambios sin guardar';
  }

  @override
  String get inputLevel => 'Nivel de entrada';

  @override
  String inputLevelValue(String db) {
    return '$db dBFS';
  }

  @override
  String get searchRecordings => 'Buscar grabaciones';

  @override
  String get clearSearch => 'Borrar búsqueda';

  @override
  String noSearchResults(String query) {
    return 'Ninguna grabación contiene «$query» en el nombre';
  }

  @override
  String get channelsMono => 'mono';

  @override
  String get channelsStereo => 'estéreo';

  @override
  String channelsMany(int count) {
    return '$count canales';
  }

  @override
  String qualityClipped(String percent) {
    return '$percent % de saturación';
  }

  @override
  String get qualitySilent => 'casi en silencio';

  @override
  String qualitySnr(int db) {
    return 'SNR ~$db dB';
  }

  @override
  String get importAudioTooltip => 'Importar audio';

  @override
  String get textGridBadge => 'Tiene TextGrid';

  @override
  String importResultOk(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count archivos importados',
      one: '1 archivo importado',
    );
    return '$_temp0';
  }

  @override
  String get importReportTitle => 'Informe de importación';

  @override
  String get notImported => 'No se han importado:';

  @override
  String wavCutShort(String actual, String declared) {
    return 'El archivo está incompleto: contiene $actual s de los $declared s que indica la cabecera.';
  }

  @override
  String get errorWav => 'El archivo no es un WAV válido.';

  @override
  String get errorWavFormat =>
      'Formatos admitidos: WAV PCM de 16, 24 o 32 bits y WAV de coma flotante de 32 bits.';

  @override
  String errorTooLong(String minutes, String limit) {
    return 'Dura $minutes min. openphon puede abrir hasta $limit min con esta frecuencia de muestreo.';
  }

  @override
  String get errorTextGrid => 'El archivo no es un TextGrid válido.';

  @override
  String get recordingActions => 'Acciones de la grabación';

  @override
  String get exportPairMenu => 'Exportar WAV + TextGrid…';

  @override
  String get delete => 'Eliminar';

  @override
  String get rename => 'Cambiar nombre';

  @override
  String get renameRecordingTitle => 'Cambiar el nombre de la grabación';

  @override
  String deleteRecordingTitle(String name) {
    return '¿Eliminar «$name»?';
  }

  @override
  String get deleteRecordingBody =>
      'El archivo de audio, las anotaciones del TextGrid y las correcciones de F0 se eliminarán definitivamente.';

  @override
  String get cancel => 'Cancelar';

  @override
  String get save => 'Guardar';

  @override
  String get discard => 'Descartar';

  @override
  String get unsavedAnnotationsTitle => '¿Guardar los cambios de la anotación?';

  @override
  String get unsavedAnnotationsBody =>
      'Esta grabación tiene cambios sin guardar en el TextGrid. Guárdelos antes de salir o descártelos.';

  @override
  String get overwriteTitle => '¿Sobrescribir los archivos existentes?';

  @override
  String overwriteBody(String stem) {
    return '«$stem» ya existe en esa carpeta.';
  }

  @override
  String get overwrite => 'Sobrescribir';

  @override
  String exportedPair(String stem) {
    return 'Exportados: $stem.wav + $stem.TextGrid';
  }

  @override
  String exportedWavOnly(String stem) {
    return 'Exportado: $stem.wav (sin TextGrid)';
  }

  @override
  String exportFailed(String error) {
    return 'Error al exportar: $error';
  }

  @override
  String get exportSave => 'Guardar en el dispositivo…';

  @override
  String get exportShare => 'Compartir…';

  @override
  String filesSaved(int count, String names) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Archivos guardados: $names',
      one: 'Archivo guardado: $names',
    );
    return '$_temp0';
  }

  @override
  String couldNotOpenRecording(String error) {
    return 'No se ha podido abrir la grabación:\n$error';
  }

  @override
  String get play => 'Reproducir';

  @override
  String get pause => 'Pausar';

  @override
  String get playSelection => 'Reproducir selección';

  @override
  String selectionSpan(String span) {
    return 'Selección $span s';
  }

  @override
  String get zoomToSelection => 'Ajustar la vista a la selección';

  @override
  String get zoomToFit => 'Ver toda la grabación';

  @override
  String get analysisSettingsTooltip => 'Ajustes de análisis';

  @override
  String get clearSelection => 'Quitar selección';

  @override
  String get undoTooltip => 'Deshacer';

  @override
  String get redoTooltip => 'Rehacer';

  @override
  String get insertBoundaryTooltip =>
      'Insertar límite en la posición del cursor';

  @override
  String get deleteBoundaryTooltip => 'Eliminar el límite seleccionado';

  @override
  String get keyEnter => 'Intro';

  @override
  String get keyDelete => 'Supr';

  @override
  String get textGridMenu => 'TextGrid';

  @override
  String get saveTextGridMenu => 'Guardar TextGrid';

  @override
  String get exportTextGridMenu => 'Exportar TextGrid…';

  @override
  String get newTextGridMenu => 'Nuevo TextGrid';

  @override
  String get exportMeasurementsMenu => 'Exportar medidas…';

  @override
  String get noIntervalTier => 'No hay ninguna capa de intervalos que medir';

  @override
  String get noLabelledIntervals => 'La capa no tiene intervalos etiquetados';

  @override
  String intervalsPastEnd(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'No se han medido $count intervalos que sobrepasan el final de la grabación.',
      one:
          'No se ha medido 1 intervalo que sobrepasa el final de la grabación.',
    );
    return '$_temp0';
  }

  @override
  String measurementsExported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Se han exportado las medidas de $count intervalos',
      one: 'Se han exportado las medidas de 1 intervalo',
    );
    return '$_temp0';
  }

  @override
  String get exportLibraryMeasurements => 'Exportar medidas de la biblioteca…';

  @override
  String measuringProgress(int done, int total) {
    return 'Midiendo $done/$total…';
  }

  @override
  String libraryMeasurementsExported(int count, int files) {
    return 'Filas exportadas: $count. Grabaciones: $files.';
  }

  @override
  String get importTextGridMenu => 'Importar TextGrid…';

  @override
  String get textGridSaved => 'TextGrid guardado';

  @override
  String get textGridExported => 'TextGrid exportado';

  @override
  String get textGridImported => 'TextGrid importado';

  @override
  String saveFailed(String error) {
    return 'Error al guardar: $error';
  }

  @override
  String importFailed(String error) {
    return 'Error al importar: $error';
  }

  @override
  String get noTextGridOpen => 'no hay ningún TextGrid';

  @override
  String get recordingNotOpen => 'la grabación no está abierta';

  @override
  String get recordingFileMissing =>
      'no se encuentra el archivo de audio de esta grabación';

  @override
  String get draftFoundTitle => '¿Recuperar los cambios sin guardar?';

  @override
  String get draftFoundBody =>
      'openphon se cerró antes de guardar la anotación de esta grabación.';

  @override
  String get recover => 'Recuperar';

  @override
  String textGridUnreadable(String error) {
    return 'No se ha podido leer el TextGrid de esta grabación: $error';
  }

  @override
  String get replaceUnreadableBody =>
      'Esta grabación tiene un TextGrid que openphon no ha podido leer. Al guardar otro se sobrescribirá.';

  @override
  String get replaceTextGridTitle => '¿Reemplazar el TextGrid actual?';

  @override
  String get replaceOnImportBody =>
      'Esta grabación ya tiene anotaciones. La importación las reemplazará y sobrescribirá el archivo anterior.';

  @override
  String get replaceOnNewBody =>
      'Se descartarán las anotaciones actuales. El archivo guardado solo se sobrescribirá al guardar.';

  @override
  String get longerTextGridTitle => 'TextGrid más largo que la grabación';

  @override
  String longerTextGridBody(String grid, String recording) {
    return 'El TextGrid termina a los $grid s y la grabación, a los $recording s. Es posible que corresponda a otra grabación. Los intervalos que sobrepasen el final de la grabación no se medirán.';
  }

  @override
  String get importAnyway => 'Importar';

  @override
  String get replace => 'Reemplazar';

  @override
  String get tapSpectrogramHint =>
      'Toque el espectrograma para leer los valores';

  @override
  String get unvoiced => '(sordo)';

  @override
  String readoutTime(String time) {
    return 'Cursor $time s';
  }

  @override
  String readoutCursor(String time, String hz) {
    return 'Cursor $time s; $hz Hz';
  }

  @override
  String readoutIntensity(String value) {
    return 'Intensidad $value';
  }

  @override
  String get waveformSemantics => 'Forma de onda';

  @override
  String get spectrogramSemantics =>
      'Espectrograma. Toque un punto para leer los valores.';

  @override
  String tierStripSemantics(String tierNames, String activeName) {
    return 'Capas de anotación: $tierNames. Capa activa: $activeName. Toque una capa para seleccionarla o toque dos veces una etiqueta para editarla.';
  }

  @override
  String get settings => 'Ajustes';

  @override
  String get language => 'Idioma';

  @override
  String get appearance => 'Apariencia';

  @override
  String get themeSystem => 'Sistema';

  @override
  String get themeLight => 'Claro';

  @override
  String get themeDark => 'Oscuro';

  @override
  String get analysisSection => 'Análisis';

  @override
  String get defaultAnalysisSettings => 'Ajustes de análisis predeterminados';

  @override
  String get usingBuiltInDefaults => 'Se usan los valores de la aplicación';

  @override
  String get customizedDefaults =>
      'Personalizados; se aplican a las grabaciones sin ajustes propios';

  @override
  String get resetAnalysisDefaults => 'Volver a los valores de la aplicación';

  @override
  String get aboutOpenphon => 'Acerca de openphon';

  @override
  String aboutVersion(String version) {
    return '$version (versión preliminar)';
  }

  @override
  String get aboutLegalese =>
      'Apache-2.0. El análisis se realiza en este dispositivo. Las grabaciones solo se comparten cuando se exportan.\n\nSi usa openphon en una investigación, cítelo así: Machado de Souza, E. openphon [software]. Universidad de Salamanca. https://doi.org/10.5281/zenodo.23100641';

  @override
  String get sheetSpectrogram => 'Espectrograma';

  @override
  String get sheetPitch => 'F0';

  @override
  String get sheetFormants => 'Formantes';

  @override
  String get sheetIntensity => 'Intensidad';

  @override
  String get sheetTracks => 'Curvas';

  @override
  String get layersTooltip => 'Mostrar';

  @override
  String get recordingSection => 'Grabación';

  @override
  String get recordingSampleRate => 'Frecuencia de muestreo';

  @override
  String get autoGain => 'Control automático de ganancia';

  @override
  String get echoCancel => 'Cancelación de eco';

  @override
  String get noiseSuppress => 'Supresión de ruido';

  @override
  String get recordingDspHint => 'No se recomienda para medidas acústicas';

  @override
  String get presetAdultMale => 'Hombre adulto';

  @override
  String get presetAdultFemale => 'Mujer adulta';

  @override
  String get presetChild => 'Niño o niña';

  @override
  String get presetClassic => 'Clásico';

  @override
  String get presetOkabeIto => 'Okabe-Ito';

  @override
  String get presetHighVisibility => 'Alta visibilidad';

  @override
  String get oneColorPerFormant => 'Un color por formante';

  @override
  String get markSize => 'Tamaño de líneas y puntos';

  @override
  String colorOptionSemantics(String track, String color) {
    return 'Color para $track: $color';
  }

  @override
  String get colorDarkBlue => 'azul oscuro';

  @override
  String get colorRed => 'rojo';

  @override
  String get colorOlive => 'verde oliva';

  @override
  String get colorBlue => 'azul';

  @override
  String get colorVermillion => 'bermellón';

  @override
  String get colorOrange => 'naranja';

  @override
  String get colorGreen => 'verde';

  @override
  String get colorPink => 'rosa';

  @override
  String get minTimeStep => 'Paso temporal mínimo';

  @override
  String get trackTimeStep => 'Paso temporal';

  @override
  String get windowLength => 'Longitud de ventana';

  @override
  String get maxFrequency => 'Frecuencia máxima';

  @override
  String get preEmphasisFrom => 'Preénfasis desde';

  @override
  String get dynamicRange => 'Rango dinámico';

  @override
  String get floor => 'F0 mínima';

  @override
  String get ceiling => 'F0 máxima';

  @override
  String get formantCeiling => 'Formante máximo';

  @override
  String get count => 'Número';

  @override
  String formantBandwidthFilter(String limit) {
    return 'Descartar los formantes con un ancho de banda superior a $limit Hz';
  }

  @override
  String get formantBandwidthFilterHint =>
      'Si se descarta F2, F3 pasa a ser F2. Praat conserva ambos.';

  @override
  String get minimumPitch => 'F0 mínima';

  @override
  String get resetToDefaults => 'Restablecer valores';

  @override
  String get apply => 'Aplicar';

  @override
  String get voiceReportTitle => 'Informe de voz';

  @override
  String voiceReportSelectionRange(String t0, String t1) {
    return 'Selección $t0-$t1 s';
  }

  @override
  String voiceReportWholeRange(String t1) {
    return 'Grabación completa, 0-$t1 s';
  }

  @override
  String voiceReportPitchRange(String floor, String ceiling) {
    return 'F0 mínima y máxima del análisis: $floor y $ceiling Hz';
  }

  @override
  String get medianF0Label => 'Mediana de F0';

  @override
  String get meanF0Label => 'Media de F0';

  @override
  String get sdF0Label => 'Desviación típica de F0';

  @override
  String get meanHnrLabel => 'Media de HNR';

  @override
  String get jitterLocalLabel => 'Jitter (local)';

  @override
  String get shimmerLocalLabel => 'Shimmer (local)';

  @override
  String get pulsePeriodsLabel => 'Periodos glotales';

  @override
  String get voiceReportSparseHint =>
      'En este tramo hay poca voz estable. Las medidas de voz requieren una vocal sostenida u otro sonido sonoro prolongado.';

  @override
  String voiceReportFailed(String error) {
    return 'Error en el informe de voz: $error';
  }

  @override
  String get reportCopied => 'Informe copiado en el portapapeles';

  @override
  String get saveSelectionWavTooltip => 'Guardar selección como WAV';

  @override
  String get loopSelectionTooltip => 'Repetir selección';

  @override
  String get playbackRateTooltip => 'Velocidad de reproducción';

  @override
  String get backupLibraryMenu => 'Hacer copia de seguridad…';

  @override
  String backupDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Copia de seguridad guardada en un ZIP: $count grabaciones',
      one: 'Copia de seguridad guardada en un ZIP: 1 grabación',
    );
    return '$_temp0';
  }

  @override
  String get libraryEmpty => 'La biblioteca está vacía';

  @override
  String get selectionSaved => 'Selección guardada';

  @override
  String get copy => 'Copiar';

  @override
  String get close => 'Cerrar';

  @override
  String get tabView => 'Ver';

  @override
  String get tabAnnotate => 'Anotar';

  @override
  String get tabF0 => 'F0';

  @override
  String get tabMeasure => 'Medir';

  @override
  String get toolZoomIn => 'Ampliar';

  @override
  String get toolShowAll => 'Ver todo';

  @override
  String get toolBoundary => 'Límite';

  @override
  String get annotateHint => 'Para anotar, cree o importe un TextGrid.';

  @override
  String get toolOctaveDown => '−1 octava';

  @override
  String get toolOctaveUp => '+1 octava';

  @override
  String get toolUnvoiced => 'Sordo';

  @override
  String get toolVoiced => 'Sonoro';

  @override
  String get toolRevert => 'Auto';

  @override
  String get toolReport => 'Informe';

  @override
  String get toolExport => 'Exportar';

  @override
  String get saveWavNeedsSelection =>
      'Para guardar un WAV, seleccione un tramo.';

  @override
  String get exportAndSaveWavNeeds =>
      'Exportar requiere un TextGrid; Guardar WAV, un tramo.';

  @override
  String get exportNeedsTextGrid =>
      'Para exportar, cree o importe un TextGrid en «Anotar».';

  @override
  String get toolSaveWav => 'Guardar WAV';

  @override
  String get editPitchTooltip => 'Editar F0';

  @override
  String get pitchEditHint =>
      'Toque un candidato para elegirlo o seleccione un tramo.';

  @override
  String get pitchEditHintZoom =>
      'Separe dos dedos para ver candidatos o elija un tramo.';

  @override
  String pitchEditedFrames(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count puntos corregidos',
      one: '1 punto corregido',
    );
    return '$_temp0';
  }

  @override
  String get octaveDownTooltip => 'Bajar una octava (selección)';

  @override
  String get octaveUpTooltip => 'Subir una octava (selección)';

  @override
  String get unvoiceTooltip => 'Marcar como sordo (selección)';

  @override
  String get voiceTooltip => 'Marcar como sonoro (selección)';

  @override
  String get revertPitchTooltip => 'Volver al valor automático (selección)';

  @override
  String pitchEditsOtherSettings(String step, String floor, String ceiling) {
    return 'Las correcciones de F0 se hicieron con un paso temporal de $step s, una F0 mínima de $floor Hz y una F0 máxima de $ceiling Hz. Recupere esos ajustes para usarlas o descártelas.';
  }

  @override
  String pitchEditsUnreadable(String error) {
    return 'No se ha podido leer el archivo de correcciones de F0: $error';
  }

  @override
  String pitchEditsSaveFailed(String error) {
    return 'No se han podido guardar las correcciones de F0: $error';
  }

  @override
  String get discardPitchEdits => 'Descartar correcciones';

  @override
  String get discardPitchEditsTitle => '¿Descartar las correcciones de F0?';

  @override
  String get discardPitchEditsBody =>
      'Se eliminarán las correcciones guardadas de esta grabación.';

  @override
  String get analysisIncomplete =>
      'Las medidas no estarán disponibles hasta que terminen todos los análisis.';

  @override
  String analysisFailed(String error) {
    return 'Error en el análisis: $error';
  }

  @override
  String analysisSettingsSaveFailed(String error) {
    return 'No se han podido guardar los ajustes de análisis: $error';
  }

  @override
  String analysisSettingsReadFailed(String error) {
    return 'No se han podido leer los ajustes de análisis guardados: $error';
  }

  @override
  String get almostSilentNotice =>
      'Grabación casi en silencio: el espectrograma exagera el ruido y no se muestran los formantes.';

  @override
  String get analysisPitchBlocked =>
      'Hay correcciones de F0 guardadas que no se pueden aplicar. Revíselas antes de exportar medidas.';

  @override
  String get enterNumber => 'Escriba un número';

  @override
  String valueRange(String low, String high) {
    return 'Entre $low y $high';
  }

  @override
  String get annotationsChanged =>
      'La anotación ha cambiado mientras se guardaba.';

  @override
  String get invalidPitchRange => 'La F0 máxima debe ser mayor que la mínima.';

  @override
  String get restorePitchSettings => 'Recuperar los ajustes de F0';

  @override
  String get batchTierTitle => 'Elija una capa de intervalos';

  @override
  String get batchTierBody =>
      'Se medirá la capa elegida en toda la biblioteca con los ajustes de análisis guardados para cada grabación. Las grabaciones que no tengan exactamente una capa con ese nombre aparecerán como excluidas.';

  @override
  String get measureLibraryAction => 'Medir biblioteca';

  @override
  String get batchNoTextGrid => 'Sin TextGrid guardado';

  @override
  String batchMissingTier(String tier) {
    return 'No hay ninguna capa de intervalos llamada «$tier»';
  }

  @override
  String batchAmbiguousTier(String tier) {
    return 'Hay más de una capa de intervalos llamada «$tier»';
  }

  @override
  String batchFailed(String error) {
    return 'No se ha podido medir: $error';
  }

  @override
  String get batchExportReportTitle => 'Informe de medidas de la biblioteca';

  @override
  String batchExportReportBody(int rows, int files, int excluded) {
    return 'Filas: $rows. Grabaciones medidas: $files. Grabaciones excluidas: $excluded. La exportación incluye un registro JSON con los ajustes, las sumas de comprobación de los archivos y todas las exclusiones.';
  }

  @override
  String get exportResults => 'Exportar resultados';

  @override
  String get restoreLibraryMenu => 'Restaurar copia de seguridad…';

  @override
  String get preparingLibraryBackup => 'Preparando la copia de seguridad…';

  @override
  String get preparingLibraryMeasurements =>
      'Preparando las medidas de la biblioteca…';

  @override
  String get validatingLibraryBackup => 'Comprobando los archivos de la copia…';

  @override
  String get restoringLibraryBackup => 'Restaurando grabaciones…';

  @override
  String get selectOneBackup =>
      'Seleccione una sola copia de seguridad ZIP de openphon.';

  @override
  String get errorNoSpace => 'No queda espacio libre suficiente.';

  @override
  String get errorNotBackup =>
      'El archivo no es una copia de seguridad de openphon o está incompleto.';

  @override
  String get errorNewerBackup =>
      'La copia de seguridad se hizo con una versión posterior de openphon.';

  @override
  String get errorDamagedBackup =>
      'La copia de seguridad está dañada. No se ha restaurado nada.';

  @override
  String get restoreRepeatedTitle =>
      'Hay grabaciones que ya están en la biblioteca';

  @override
  String restoreRepeatedBody(int total, int repeated) {
    return 'Grabaciones en la copia de seguridad: $total. Ya están en la biblioteca, con el mismo audio: $repeated. Si se restauran todas, estas aparecerán repetidas.';
  }

  @override
  String get restoreMissing => 'Solo las que faltan';

  @override
  String get restoreAll => 'Restaurar todas';

  @override
  String restoreDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count grabaciones restauradas. Se conservan las que ya existían.',
      one: '1 grabación restaurada. Se conservan las que ya existían.',
    );
    return '$_temp0';
  }

  @override
  String restoreFailed(String error) {
    return 'Error al restaurar: $error';
  }
}
