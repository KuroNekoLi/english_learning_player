String normalizeOriginalContextWord(String value) {
  final word = value.trim().toLowerCase().replaceAll('’', "'");
  return RegExp(r"^[a-z]+(?:'[a-z]+)*$").hasMatch(word) ? word : '';
}
