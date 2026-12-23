import '../../l10n/app_localizations.dart';

/// Numbers for the screen, with the decimal mark of the language. Exports
/// always use the point.
extension DisplayNumbers on AppLocalizations {
  bool get decimalComma => localeName.startsWith('es');

  String number(double value, int digits) =>
      localized(value.toStringAsFixed(digits));

  String localized(String number) =>
      decimalComma ? number.replaceAll('.', ',') : number;
}
