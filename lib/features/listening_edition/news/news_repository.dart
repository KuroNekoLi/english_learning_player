import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

import '../edition_repository.dart';
import 'news_catalog.dart';

class NewsRepository {
  static const storage = 'elp.newsroom.srt.v2';
  static Future<void> purge(String profile) async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in [
      EditionRepository.journalKey(profile),
      '$storage.$profile',
    ]) {
      if (prefs.containsKey(key) && !await prefs.remove(key)) {
        throw StateError('Unable to reset local readings.');
      }
    }
  }

  static Future<List<Article>> load(
    String profile, {
    bool strict = false,
  }) async {
    final articles = <Article>[];
    try {
      final json = jsonDecode(
        await rootBundle.loadString(
          'assets/newsroom/current.json',
          cache: false,
        ),
      ) as List;
      articles.addAll(json.map((m) => Article.parse(m)).toList());
    } catch (_) {
      // An unavailable optional issue must not disable the live catalog or private imports.
      if (strict) rethrow;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final s in prefs.getStringList('$storage.$profile') ?? <String>[]) {
        articles.add(Article.parse(jsonDecode(s)));
      }
    } catch (_) {
      /* Browser storage may be disabled. The base library works offline. */
    }
    return articles;
  }

  static Future<Article?> importFile(
    String profile,
    bool Function() current, {
    required bool podcast,
  }) async {
    final picked = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(
          label: '雙語字幕',
          extensions: ['srt'],
          uniformTypeIdentifiers: ['public.plain-text', 'public.data'],
          mimeTypes: ['application/x-subrip', 'text/plain'],
        ),
      ],
    );
    if (picked == null || !current()) return null;
    if (await picked.length() > 1024 * 1024) {
      throw const FormatException('每份字幕上限為 1 MB。');
    }
    final data = subtitleData(
      picked.name.replaceFirst(RegExp(r'\.srt$', caseSensitive: false), ''),
      utf8.decode(await picked.readAsBytes()),
    );
    if (podcast) data['podcast'] = true;
    final article = Article.parse(data);
    final prefs = await SharedPreferences.getInstance();
    if (!current()) return null;
    final entries = prefs.getStringList('$storage.$profile') ?? <String>[];
    final existing = entries.indexWhere(
      (s) => jsonDecode(s)['id'] == article.id,
    );
    if (existing >= 0) {
      final previous = Article.parse(jsonDecode(entries[existing]));
      if (!podcast || previous.importedPodcast) return previous;
    }
    final next = [...entries];
    if (existing >= 0) {
      next.removeAt(existing);
    }
    if (!await prefs.setStringList('$storage.$profile', [
      ...next,
      jsonEncode(data),
    ])) {
      throw const FormatException('裝置儲存空間不足。');
    }
    return article;
  }
}
