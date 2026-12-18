import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

import 'news_catalog.dart';

class NewsRepository {
  static const storage = 'elp.newsroom.srt.v2';
  static Future<List<Article>> load() async {
    final json = jsonDecode(await rootBundle.loadString('news.json')) as List;
    final articles = json.map((m) => Article.parse(m)).toList();
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final s in prefs.getStringList(storage) ?? <String>[]) {
        articles.add(Article.parse(jsonDecode(s)));
      }
    } catch (_) {
      /* Browser storage may be disabled. The base library works offline. */
    }
    return articles;
  }

  static Future<Article?> importFile() async {
    final picked = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(label: '雙語字幕', extensions: ['srt']),
      ],
    );
    if (picked == null) return null;
    if (await picked.length() > 1024 * 1024) {
      throw const FormatException('試用版每份字幕上限為 1 MB。');
    }
    final data = subtitleData(
      picked.name.replaceFirst(RegExp(r'\.srt$', caseSensitive: false), ''),
      utf8.decode(await picked.readAsBytes()),
    );
    final article = Article.parse(data);
    final prefs = await SharedPreferences.getInstance();
    final entries = prefs.getStringList(storage) ?? <String>[];
    if (!entries.any((s) => jsonDecode(s)['id'] == article.id)) {
      if (!await prefs.setStringList(storage, [...entries, jsonEncode(data)])) {
        throw const FormatException('瀏覽器儲存空間不足。');
      }
    }
    return article;
  }
}
