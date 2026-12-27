import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/firebase/firebase_http.dart';
import 'package:english_learning_player/features/dictionary/data/dictionary_api.dart';
import 'package:english_learning_player/features/dictionary/data/dictionary_repository.dart';
import 'package:english_learning_player/features/dictionary/data/mapper/word_mapper.dart';
import 'package:english_learning_player/features/dictionary/data/model/word_response_dto.dart';
import 'package:flutter_test/flutter_test.dart';

const wordFixture = <String, dynamic>{
  'word': 'example',
  'pronunciations': {'uk': '/ɪɡˈzɑːmpəl/', 'us': '/ɪɡˈzæmpəl/'},
  'entries': [
    {
      'part_of_speech': 'noun',
      'definitions': [
        {
          'en_definition': 'A thing characteristic of its kind.',
          'zh_definition': '例子；實例',
          'examples': [
            {'example_text': 'This is a good example.'},
          ],
        },
      ],
    },
  ],
};

void main() {
  late LocalDatabase database;
  late _FakeDictionaryApi api;
  late SqliteDictionaryRepository repository;

  setUp(() async {
    database = LocalDatabase(NativeDatabase.memory());
    api = _FakeDictionaryApi();
    repository = SqliteDictionaryRepository(database: database, api: api);
  });

  tearDown(() async => database.close());

  test('maps BlackCatNews response fields to the Word model', () {
    final response = WordResponseDto.fromJson(wordFixture);
    final word = response.toDomain();

    expect(word.word, 'example');
    expect(word.pronunciations.uk, '/ɪɡˈzɑːmpəl/');
    expect(word.entries.single.partOfSpeech, 'noun');
    expect(word.entries.single.definitions.single.zhDefinition, '例子；實例');
    expect(word.entries.single.definitions.single.examples.map((e) => e.text), [
      'This is a good example.',
    ]);
    expect(WordResponseDto.fromJson(response.toJson()).toJson(), wordFixture);
  });

  test('maps ECDICT response with a generic phonetic and no examples', () {
    final fixture = <String, dynamic>{
      'word': 'hello',
      'pronunciations': {'uk': null, 'us': null, 'phonetic': "hә'lәu"},
      'entries': [
        {
          'part_of_speech': 'interjection',
          'definitions': [
            {'en_definition': '', 'zh_definition': '喂, 嘿', 'examples': []},
          ],
        },
      ],
    };
    final response = WordResponseDto.fromJson(fixture);
    final word = response.toDomain();

    expect(word.pronunciations.uk, isNull);
    expect(word.pronunciations.us, isNull);
    expect(word.pronunciations.phonetic, "hә'lәu");
    expect(word.entries.single.definitions.single.enDefinition, isEmpty);
    expect(word.entries.single.definitions.single.zhDefinition, '喂, 嘿');
    expect(word.entries.single.definitions.single.examples, isEmpty);
    expect(WordResponseDto.fromJson(response.toJson()).toJson(), fixture);
  });

  test(
    'calls the BlackCatNews word endpoint and maps its JSON response',
    () async {
      final http = _FakeFirebaseHttp();
      final result = await BlackCatNewsDictionaryApi(http)
          .lookupWord('example');

      expect(
        http.requestedUri,
        Uri.https('dictionary.kuronekoli.uk', '/word/example'),
      );
      expect(
        result.entries.single.definitions.single.examples.single.exampleText,
        'This is a good example.',
      );
    },
  );

  test(
    'fetches a cache miss once and returns the saved word next time',
    () async {
      final first = await repository.lookupWord(' Example ');
      repository = SqliteDictionaryRepository(database: database, api: api);
      final second = await repository.lookupWord('EXAMPLE');

      expect(first.word, 'example');
      expect(second.entries.single.definitions.single.zhDefinition, '例子；實例');
      expect(api.calls, 1);
      final row = await database
          .customSelect('SELECT word FROM dictionary_words')
          .getSingle();
      expect(row.read<String>('word'), 'example');
    },
  );

  test('keeps cache after database reopen and isolates profiles', () async {
    final root = await Directory.systemTemp.createTemp('elp-dictionary-');
    addTearDown(() => root.delete(recursive: true));
    final storage = AccountDatabaseService(supportDirectory: root);
    final owner = AccountScope('owner');
    final first = await storage.open(owner);
    try {
      await SqliteDictionaryRepository(
        database: first,
        api: api,
      ).lookupWord('example');
    } finally {
      await first.close();
    }

    api.error = StateError('offline');
    final reopened = await storage.open(owner);
    addTearDown(reopened.close);
    final other = await storage.open(AccountScope('reader', cloudUid: 'owner'));
    addTearDown(other.close);
    final hit = await SqliteDictionaryRepository(
      database: reopened,
      api: api,
    ).lookupWord('EXAMPLE');
    expect(hit.word, 'example');
    expect(api.calls, 1);

    await expectLater(
      SqliteDictionaryRepository(
        database: other,
        api: api,
      ).lookupWord('example'),
      throwsStateError,
    );
    expect(api.calls, 2);
  });

  test('coalesces concurrent lookups for the same normalized word', () async {
    final results = await Future.wait([
      repository.lookupWord(' Example '),
      repository.lookupWord('EXAMPLE'),
    ]);

    expect(results.map((word) => word.word), ['example', 'example']);
    expect(api.calls, 1);
  });

  test(
    'uses valid legacy cache indefinitely without refreshing from the API',
    () async {
      await database.customStatement(
        'INSERT INTO dictionary_words VALUES (?, ?, ?, ?)',
        ['example', jsonEncode(wordFixture), 1, 1],
      );
      expect((await repository.lookupWord('example')).word, 'example');
      await repository.lookupWord('example');
      expect(api.calls, 0);
      final row = await database
          .customSelect(
            'SELECT cached_at_ms, last_lookup_at_ms FROM dictionary_words',
          )
          .getSingle();
      expect(row.read<int>('cached_at_ms'), 1);
      expect(row.read<int>('last_lookup_at_ms'), greaterThan(1));
    },
  );

  test(
    'replaces an unreadable local row after a successful API lookup',
    () async {
      await database.customStatement(
        'INSERT INTO dictionary_words VALUES (?, ?, ?, ?)',
        ['example', '{invalid json', 1, 1],
      );

      final result = await repository.lookupWord('example');

      expect(result.word, 'example');
      expect(api.calls, 1);
      final row = await database
          .customSelect('SELECT payload_json FROM dictionary_words')
          .getSingle();
      expect(jsonDecode(row.read<String>('payload_json')), wordFixture);
    },
  );

  test('propagates API failure without inserting a fake cache entry', () async {
    api.error = StateError('offline');

    await expectLater(repository.lookupWord('example'), throwsStateError);
    expect(
      await database.customSelect('SELECT word FROM dictionary_words').get(),
      isEmpty,
    );
  });

  test('rejects phrases and punctuation before calling the API', () async {
    await expectLater(repository.lookupWord('two words'), throwsArgumentError);
    await expectLater(repository.lookupWord('../word'), throwsArgumentError);
    expect(api.calls, 0);
  });
}

final class _FakeDictionaryApi implements DictionaryApi {
  int calls = 0;
  Object? error;

  @override
  Future<WordResponseDto> lookupWord(String word) async {
    calls++;
    if (error case final exception?) throw exception;
    return WordResponseDto.fromJson(wordFixture);
  }

  @override
  void close() {}
}

final class _FakeFirebaseHttp extends FirebaseHttp {
  _FakeFirebaseHttp() : super.platform();

  Uri? requestedUri;

  @override
  Future<FirebaseResponse> send(
    String method,
    Uri uri, {
    Future<String> Function()? authorization,
    String? contentType,
    Map<String, String> headers = const {},
    List<int>? bytes,
    Stream<List<int>>? body,
    int? length,
  }) async {
    expect(method, 'GET');
    requestedUri = uri;
    return FirebaseResponse(
      200,
      Stream.value(utf8.encode(jsonEncode(wordFixture))),
    );
  }

  @override
  void close() {}
}
