import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_source.dart';
import 'package:english_learning_player/features/learning_content/services/learning_sidecar_importer.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/chatgpt_learning_kit/engine.dart';
import '../../tool/learning_batch/batch_contract.dart';
import '../features/learning_content/learning_repository_test.dart'
    show scope, seed, count, original;
import 'learning_batch_test.dart' show fixtureItems;

const fixture = 'test/fixtures/learning_content/synthetic.srt';
const portableFixture =
    'test/fixtures/learning_content/chatgpt_kit.synthetic.learning.json';
void main() {
  test('T-LC-10 v1 artifact remains valid; v2 preserves canonical anchors and item IDs', () {
    final source = File(fixture).readAsBytesSync();
    final input = {'srtBase64': base64Encode(source)};
    final plan = runKit({'action': 'prepare', ...input});
    final chunk = asObject(asArray(plan['chunks']).single)['chunkId'] as String;
    final result = runKit({
      'action': 'assemble',
      ...input,
      'jobId': plan['jobId'],
      'generatedAt': '2026-12-02T00:00:00Z',
      'responses': {
        chunk: {
          'chunkId': chunk,
          'topics': ['synthetic'],
          'items': fixtureItems(),
        },
      },
    });
    final portable = File(portableFixture).readAsBytesSync();
    final modern = base64Decode(asString(result['documentBase64']));
    final oldPayload =
        jsonDecode(utf8.decode(portable)) as Map<String, dynamic>;
    final newPayload = jsonDecode(utf8.decode(modern)) as Map<String, dynamic>;
    for (final field in ['schemaVersion', 'source', 'sentences', 'items']) {
      expect(newPayload[field], oldPayload[field]);
    }
    expect(
      newPayload['generation']['engineVersion'],
      qualityAwareEngineVersion,
    );
    expect(oldPayload['generation']['engineVersion'], 'codepilot-batch-v1');
    final modernReport = runKit({
      'action': 'validate',
      ...input,
      'documentBase64': base64Encode(modern),
    });
    expect(modernReport['sha256'], result['sha256']);
    final report = runKit({
      'action': 'validate',
      ...input,
      'documentBase64': base64Encode(portable),
    });
    expect(report['sha256'], isNot(result['sha256']));
    expect(report['items'], 4);
    final doc = const LearningContentValidator().validate(
      portable,
      LearningSource.fromSrt(source),
    );
    final old = const LearningContentValidator().decode(original());
    expect(
      doc.items.map((i) => i['itemId']).toSet(),
      asArray(old['items']).map((i) => asObject(i)['itemId']).toSet(),
    );
  });
  test('T-LC-10 native validator still rejects floating schema version', () {
    final source = LearningSource.fromSrt(File(fixture).readAsBytesSync());
    final payload = asObject(
      jsonDecode(File(portableFixture).readAsStringSync()),
    );
    payload['schemaVersion'] = 1.0;
    expect(
      () => const LearningContentValidator().validate(
        utf8.encode(jsonEncode(payload)),
        source,
      ),
      throwsA(
        isA<LearningValidationException>().having(
          (e) => e.code,
          'code',
          'invalidEnum',
        ),
      ),
    );
  });
  test(
    'T-LC-10 actual importer and Drift accept exported portable JS sidecar',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seed(db, scope, 'kit', offset: 250);
      final repo = SqliteLearningContentRepository(scope: scope, database: db);
      final importer = LearningSidecarImporter(repo);
      final body = File(portableFixture).readAsBytesSync();
      final target = matchLearningSidecar('article.learning.json', [
        (materialId: 'kit', mediaPath: 'article.m4a'),
      ]);
      expect(target, 'kit');
      final revision = await importer.importForMaterial(
        materialId: target!,
        sourceName: 'article.learning.json',
        bytes: Stream.value(body),
        byteLength: body.length,
      );
      final snap = await repo.current('kit');
      expect(snap!.canLocate, isTrue);
      expect(snap.revision.documentId, revision.documentId);
      final notes = projectLearningNotes(
        snapshot: snap,
        materialTitle: 'Kit test',
        history: await repo.history('kit'),
        pendingCount: 0,
      );
      expect(notes.notes, hasLength(4));
      expect(
        LearningNotesCategory.values.every((c) => notes.filter(c).isNotEmpty),
        isTrue,
      );
      final phrase = notes.notes.singleWhere(
        (n) => n.category == LearningNotesCategory.expression,
      );
      expect(phrase.contexts.single.cueIds, hasLength(2));
      expect(phrase.contexts.single.originalContext!.startMs, 1250);
      expect(phrase.contexts.single.originalContext!.endMs, 6250);
      await importer.importForMaterial(
        materialId: 'kit',
        sourceName: 'article.learning.json',
        bytes: Stream.value(body),
        byteLength: body.length,
      );
      expect(await count(db, 'learning_documents'), 1);
      expect(await count(db, 'learning_current'), 1);
    },
  );
  test('P0 newly exported v2 document imports into actual Drift repository', () async {
    const content =
        '1\n00:00:00,000 --> 00:00:02,000\nWe counted them.\n我們數過了。\n\n2\n00:00:02,000 --> 00:00:04,000\n93.\n九十三。\n\n3\n00:00:04,000 --> 00:00:06,000\nThe answer was correct.\n答案正確。\n';
    final db = LocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, scope, 'numeric-kit', content: content);
    final input = {'srtBase64': base64Encode(utf8.encode(content))};
    final plan = runKit({'action': 'prepare', ...input});
    final chunk = asObject(asArray(plan['chunks']).single)['chunkId'] as String;
    final item = Map<String, Object?>.from(
      fixtureItems().firstWhere((i) => i['kind'] == 'vocabulary'),
    );
    item['key'] = 'correct-adjective-accurate';
    item['displayText'] = 'correct';
    item['meaningZhTw'] = '正確的';
    item['explanationZhTw'] = '形容答案正確。';
    item['details'] = {
      'lemma': 'correct',
      'partOfSpeech': 'adjective',
      'sense': 'accurate',
      'collocations': ['correct answer'],
      'wordFamily': ['correctly'],
    };
    item['generatedExamples'] = [
      {'english': 'Your answer is correct.', 'zhTw': '你的答案是正確的。'},
    ];
    item['occurrences'] = [
      {'sentenceId': 's2', 'matchedText': 'correct'},
    ];
    final assembled = runKit({
      'action': 'assemble',
      ...input,
      'jobId': plan['jobId'],
      'generatedAt': '2026-12-02T00:00:00Z',
      'responses': {
        chunk: {
          'chunkId': chunk,
          'topics': ['numbers'],
          'items': [item],
        },
      },
    });
    final body = base64Decode(asString(assembled['documentBase64']));
    final report = runKit({
      'action': 'validate',
      ...input,
      'documentBase64': base64Encode(body),
    });
    expect(report['items'], 1);
    final repo = SqliteLearningContentRepository(scope: scope, database: db);
    final importer = LearningSidecarImporter(repo);
    await importer.importForMaterial(
      materialId: 'numeric-kit',
      sourceName: 'numeric.learning.json',
      bytes: Stream.value(body),
      byteLength: body.length,
    );
    final snap = (await repo.current('numeric-kit'))!;
    expect(snap.canLocate, isTrue);
    final items = await repo.items(
      'numeric-kit',
      kind: LearningItemKind.vocabulary,
    );
    final occurrence = asObject(asArray(items.single['occurrences']).single);
    expect(snap.playbackRange(occurrence), (startMs: 4000, endMs: 6000));
    expect(await count(db, 'learning_documents'), 1);
  });
}
