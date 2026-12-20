/// A language the AI chat can translate a message to.
class TranslationLanguage {
  const TranslationLanguage(
    this.code,
    this.englishName,
    this.nativeName, {
    this.localizeName = false,
  });

  /// ISO code (built-in languages) or custom language id.
  final String code;

  /// English name, used to ask the model for the translation and, when
  /// [localizeName] is set, as the localization key for the UI label.
  final String englishName;

  /// Name as configured in the account settings, used for custom languages.
  final String nativeName;

  /// Whether [englishName] should be translated through the UI localization.
  final bool localizeName;
}

const TranslationLanguage kEnglishLanguage =
    TranslationLanguage('en', 'English', 'English', localizeName: true);

const TranslationLanguage kRussianLanguage =
    TranslationLanguage('ru', 'Russian', 'Русский', localizeName: true);

/// Finds the language stored under [code] in [languages].
TranslationLanguage? translationLanguageFor(
  String code,
  List<TranslationLanguage> languages,
) {
  final wanted = code.trim().toLowerCase();
  for (final language in languages) {
    if (language.code == wanted) return language;
  }
  return null;
}
