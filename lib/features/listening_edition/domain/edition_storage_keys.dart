/// SharedPreferences keys for the listening edition and newsroom journal.
/// Kept as pure Dart constants so domain and data layers stay decoupled.
const String editionGuestProfile = 'local-default';
const String editionDefaultStorageKey = 'elp.listening.preview.v1';

String editionJournalKey(String profile) => 'elp.newsroom.journal.v1.$profile';
