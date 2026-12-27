import 'word.dart';

abstract interface class DictionaryRepository {
  Future<Word> lookupWord(String word);
}

String normalizeDictionaryWord(String value) {
  final word = value.trim().toLowerCase();
  return RegExp(r"^[a-z]+(?:['’][a-z]+)*$").hasMatch(word) ? word : '';
}
