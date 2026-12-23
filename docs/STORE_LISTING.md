# Store listing

These texts are for version 0.1.0, build 6. Nothing has been submitted to a store. The files in `fastlane/metadata/android/`, which F-Droid reads, contain the same texts.

## English

Name: openphon

Short description: Record, inspect and annotate speech on your phone or tablet.

openphon is a phonetics app for recording, measuring and annotating speech on a phone or tablet.

Record WAV audio with a level meter that warns of clipping, or import WAV files. Recording continues with the screen off.

See the waveform and the spectrogram with F0, intensity and formant tracks. Tap to read values, drag to select a stretch, pinch to zoom, and play the selection in a loop or at half speed.

Set the pitch range and the formant ceiling for each recording, and correct F0 errors by hand.

Annotate with interval and point tiers and exchange TextGrid files with Praat. A TextGrid created in the app has one interval tier. Imported TextGrids keep all their tiers.

Export the duration, F0, formants and intensity of each labelled interval as CSV, for one recording or for the whole library, and save the files to the device or share them. The voice report gives HNR, jitter and shimmer for sustained vowels.

The analysis runs on the device. The app has no accounts or advertising, and recordings leave it only when you export them. System backups do not include the library, so make a backup in the app before you remove it or change device.

The interface is in English and Spanish. The code is open source, and a public report compares the measurements with those of Praat. openphon is not a medical device and does not give diagnoses.

## Spanish

Nombre: openphon

Descripción breve: Grabe, analice y anote el habla en el teléfono o en la tableta.

openphon es una aplicación de fonética para grabar, medir y anotar el habla en un teléfono o en una tableta.

Grabe audio o importe archivos WAV. Al grabar, un medidor de nivel avisa si hay saturación. La grabación continúa con la pantalla apagada.

Consulte la forma de onda y el espectrograma con las curvas de F0, intensidad y formantes. Toque para leer los valores, arrastre para seleccionar un tramo, separe dos dedos para ampliarlo y escuche la selección en bucle o a media velocidad.

Elija para cada grabación la F0 mínima, la F0 máxima y el formante máximo. Los errores de F0 se corrigen a mano.

Anote en capas de intervalos y de puntos, mueva los límites con el dedo e intercambie archivos TextGrid con Praat. Un TextGrid creado en la aplicación tiene una capa de intervalos. Los importados conservan todas las capas.

Exporte a CSV la duración, la F0, los formantes y la intensidad de cada intervalo etiquetado, en una grabación o en toda la biblioteca. Los archivos se pueden guardar en el dispositivo o compartir. El informe de voz da la HNR, el jitter y el shimmer de las vocales sostenidas.

El análisis se realiza en el dispositivo. No hay cuentas ni publicidad y las grabaciones solo salen de la aplicación cuando se exportan. Las copias de seguridad del sistema no incluyen la biblioteca: haga una copia desde la aplicación antes de desinstalarla o de cambiar de dispositivo.

La interfaz está en español y en inglés. El código es abierto y un informe público compara las medidas con las de Praat. openphon no es un producto sanitario ni ofrece diagnósticos.

## Submission information

| Field | Value |
|---|---|
| Application identifier | `app.openphon.openphon` on Android and iOS |
| Version and build | 0.1.0, build 6 |
| Languages | English and Spanish |
| Suggested category | Education |
| Support | https://github.com/emmachados/openphon/issues |
| Privacy policy | https://emmamachado.com/openphon/privacy.html |
| Source code | https://github.com/emmachados/openphon |

Notes for the reviewer: no account is needed. Allow the microphone and tap
Record, or tap Import audio to open a WAV file, and select the recording in
the library to see its analysis. TextGrid, in the Annotate tab, creates or
imports annotations. Export, in the Measure tab, exports the measurements of
a recording, and the library menu exports those of all recordings and the
backup.

## Privacy answers

These answers follow from the source code of build 6. Check them again if a
network service, a collection SDK or an automatic upload is added.

| Question | Answer | Basis |
|---|---|---|
| Google Play: data collected or shared | None | Recordings, analysis and annotations stay on the device. Exports start with an action of the user and go to the folder or the app that the user chooses. |
| App Store: data collected | None | The developer and third parties receive no recordings, annotations, identifiers or usage data. |
| Tracking and advertising | No | The app has no advertising or tracking component, and `NSPrivacyTracking` is false. |
| Accounts | None | Every function is available without an account. |
| Microphone | Recording | `RECORD_AUDIO` on Android and `NSMicrophoneUsageDescription` on iOS. Import and analysis do not need it. |
| Android foreground service, microphone type | Recording with the screen off | The service runs only during a recording, which the user starts and stops, and shows a notification. |
| iOS background audio | Recording with the screen off | `UIBackgroundModes` contains `audio`. |
| iOS privacy manifest | File timestamps | The app reads the dates of its own files and of those the user selects. |

Google does not count processing on the device as collection, or a transfer
that the user starts as sharing ([Data safety
form](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en)).
Apple does not count processing on the device as collection ([App Privacy
Details](https://developer.apple.com/app-store/app-privacy-details/)).

## Still needed

- Google Play asks for a declaration of the microphone foreground service,
  with a description, the effect of interrupting it and a link to a video
  ([foreground service
  requirements](https://support.google.com/googleplay/android-developer/answer/13392821?hl=en)).
- Screenshots, age rating, price, target age groups, territories and public
  contact details.
- Apple Developer enrollment and access to a Google Play account.
