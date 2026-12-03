import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_schema.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../tool/learning_batch/batch_contract.dart';
import '../../tool/learning_batch/batch_runner.dart';

const fixture = 'test/fixtures/learning_content/synthetic';
const stamp = '2026-12-01T00:00:00Z';
LearningJson objectFile(String path) =>
    asObject(jsonDecode(File(path).readAsStringSync()));
void writeJson(String path, Object? value) =>
    File(path).writeAsStringSync(jsonEncode(value));
LearningJson candidateItem(LearningJson input) {
  final item = asObject(jsonDecode(jsonEncode(input)));
  item.remove('itemId');
  item['occurrences'] = [
    for (final raw in asArray(item['occurrences']))
      {
        'sentenceId': asObject(raw)['sentenceId'],
        'matchedText': asObject(raw)['matchedText'],
      },
  ];
  return item;
}

List<LearningJson> fixtureItems() =>
    asArray(objectFile('$fixture.learning.json')['items'])
        .map((v) => candidateItem(asObject(v)))
        .toList();
LearningJson response(BatchChunk chunk, List<LearningJson> items) => {
  'chunkId': chunk.id,
  'topics': ['news'],
  'items': items,
};

void main() {
  late Directory temp;
  late String work, input;
  late LearningBatchRunner runner;
  late LearningSource source;
  late BatchJob job;
  final profile = BatchProfile(analysisProfile: 'synthetic');
  setUp(() {
    temp = Directory.systemTemp.createTempSync('elp-learning-batch-test-');
    work = p.join(temp.path, 'work');
    input = p.join(temp.path, 'news.srt');
    File('$fixture.srt').copySync(input);
    runner = LearningBatchRunner(work);
    source = LearningSource.fromSrt(File(input).readAsBytesSync());
    job = BatchJob.load(input, null, profile);
  });
  tearDown(() => temp.deleteSync(recursive: true));
  String draft() => p.join(work, job.id, 'review.learning.json');
  String responsePath(BatchJob j, BatchChunk chunk) =>
      p.join(work, j.id, '${chunk.id}.response.json');
  void prepare() => runner.prepare([input], profile: profile);
  void fill(BatchJob j, [List<LearningJson>? items]) {
    for (final chunk in j.chunks) {
      final core = chunk.core.map((s) => s.id).toSet();
      final selected = (items ?? fixtureItems())
          .where(
            (item) =>
                asArray(item['occurrences'])
                    .every((o) => core.contains(asObject(o)['sentenceId'])),
          )
          .toList();
      writeJson(responsePath(j, chunk), response(chunk, selected));
    }
  }

  String assemble() {
    final row = runner.assemble(generatedAt: stamp).rows.single;
    expect(row['status'], 'readyForReview', reason: row.toString());
    return row['sha256'] as String;
  }

  test('T-LC-07 chunk plan is deterministic, bounded, no sentence split and overlap read-only', () {
    final chunks = makeChunks(source, 'test', budget: 44, coreBudget: 35);
    expect(chunks.length, 2);
    expect(
      chunks.expand((c) => c.core).map((s) => s.id),
      source.sentences.map((s) => s.id),
    );
    expect(chunks.first.context.single.id, 's1');
    expect(chunks.last.context.single.id, 's0');
    for (final c in chunks) {
      expect(
        [...c.core, ...c.context].fold<int>(0, (n, s) => n + s.text.length),
        lessThanOrEqualTo(44),
      );
    }
    expect(
      makeChunks(source, 'test', budget: 44, coreBudget: 35).map((c) => c.id),
      chunks.map((c) => c.id),
    );
    final oversized = makeChunks(source, 'test', budget: 20, coreBudget: 20);
    expect(oversized.expand((c) => c.core), source.sentences);
    for (final c in oversized.where(
      (c) => c.core.any((s) => s.text.length > 20),
    )) {
      expect(c.core, hasLength(1));
      expect(c.context, isEmpty);
    }
  });

  test('T-LC-10 oversized sentence gets a singleton chunk without truncation', () {
    final long = 'A ${List.filled(1500, 'word').join(' ')}.';
    final text =
        '1\n00:00:00,000 --> 00:00:02,000\nWe agree.\n\n'
        '2\n00:00:02,000 --> 00:00:04,000\n$long\n\n'
        '3\n00:00:04,000 --> 00:00:06,000\nWe agree.';
    final src = LearningSource.fromSrt(utf8.encode(text));
    final chunks = makeChunks(src, 'oversized');
    expect(chunks.expand((c) => c.core), src.sentences);
    expect(chunks, hasLength(3));
    expect(chunks[1].core.single.text, long);
    expect(chunks[1].context, isEmpty);
    expect(
      makeChunks(src, 'oversized').map((c) => c.id),
      chunks.map((c) => c.id),
    );
    final invalid = LearningSource.fromSrt(
      utf8.encode(
        '1\n00:00:00,000 --> 00:00:02,000\nA ${List.filled(5000, 'word').join(' ')}.',
      ),
    );
    expect(
      () => makeChunks(invalid, 'invalid'),
      throwsA(
        isA<BatchException>().having(
          (e) => e.code,
          'code',
          'sentenceExceedsSchemaLimit',
        ),
      ),
    );
  });

  test(
    'T-LC-07 derived candidate contract rejects model IDs and time offsets',
    () {
      final schema = candidateContract(
        asObject(jsonDecode(learningSchemaJson)),
      );
      final items = asObject(asObject(schema['properties'])['items']);
      final variants = asArray(asObject(items['items'])['oneOf']);
      expect(variants.length, 4);
      for (final raw in variants) {
        final properties = asObject(asObject(raw)['properties']);
        expect(properties.containsKey('itemId'), isFalse);
        final occurrence = asObject(
          asObject(properties['occurrences'])['items'],
        );
        expect(asObject(occurrence['properties']).keys.toSet(), {
          'sentenceId',
          'matchedText',
          'matchIndex',
        });
        expect(occurrence['additionalProperties'], isFalse);
      }
    },
  );

  test(
    'T-LC-07 actual four kinds, deterministic item IDs and cross-cue anchors',
    () {
      final chunk = job.chunks.single;
      final doc = assembleBatch(
        source: source,
        chunks: job.chunks,
        responses: {chunk.id: response(chunk, fixtureItems())},
        profile: profile,
        generatedAt: stamp,
      );
      expect(doc.items.map((item) => item['kind']).toSet(), {
        'vocabulary',
        'expression',
        'grammar',
        'sentenceAnalysis',
      });
      final expression = doc.items.singleWhere(
        (i) => i['kind'] == 'expression',
      );
      final occurrence = asObject(asArray(expression['occurrences']).single);
      expect(expression['itemId'], learningItemId(expression));
      expect(occurrence['start'], 13);
      expect(occurrence['end'], 28);
      expect(doc.resolveOccurrence(occurrence).length, 2);
      expect(doc.json['source'], source.toJson());
    },
  );

  test('T-LC-07 repeated matching requires an explicit index; reject invented text, context and offsets', () {
    final s = LearningSource.fromSrt(
      utf8.encode('1\n00:00:00,000 --> 00:00:03,000\nWe agree and agree.\n'),
    );
    final core = {for (final sentence in s.sentences) sentence.id: sentence};
    final id = s.sentences.single.id;
    final request = <String, Object?>{'sentenceId': id, 'matchedText': 'agree'};
    expect(
      () => resolveCandidateOccurrence(request, core, s),
      throwsA(isA<BatchException>()),
    );
    final second = resolveCandidateOccurrence(
      {...request, 'matchIndex': 1},
      core,
      s,
    );
    expect(second['start'], 13);
    expect(
      () => resolveCandidateOccurrence({...request, 'matchIndex': 2}, core, s),
      throwsA(isA<BatchException>()),
    );
    expect(
      () => resolveCandidateOccurrence(
        {...request, 'matchIndex': 0, 'start': 3},
        core,
        s,
      ),
      throwsA(isA<BatchException>()),
    );
    expect(
      () => resolveCandidateOccurrence(
        {...request, 'matchedText': 'invented'},
        core,
        s,
      ),
      throwsA(isA<BatchException>()),
    );
    expect(
      () => resolveCandidateOccurrence({...request, 'matchIndex': 0}, {}, s),
      throwsA(isA<BatchException>()),
    );
  });

  test(
    'T-LC-07 exact semantic duplicates merge, conflicting metadata rejected',
    () {
      final chunk = job.chunks.single;
      final item = fixtureItems().first;
      final doc = assembleBatch(
        source: source,
        chunks: job.chunks,
        responses: {
          chunk.id: response(chunk, [item, item]),
        },
        profile: profile,
        generatedAt: stamp,
      );
      expect(doc.items.length, 1);
      expect(asArray(doc.items.single['occurrences']).length, 1);
      expect(
        () => assembleBatch(
          source: source,
          chunks: job.chunks,
          responses: {
            chunk.id: response(chunk, [
              item,
              {...item, 'meaningZhTw': '不同詞義'},
            ]),
          },
          profile: profile,
          generatedAt: stamp,
        ),
        throwsA(isA<BatchException>()),
      );
    },
  );

  test('T-LC-07 dry run makes no files; plan/prepare deterministic and resumes existing responses', () {
    expect(
      runner
          .prepare([input], profile: profile, dryRun: true)
          .rows
          .single['status'],
      'prepared',
    );
    expect(Directory(work).existsSync(), isFalse);
    expect(File(job.output).existsSync(), isFalse);
    prepare();
    final manifest = File(runner.manifest).readAsStringSync();
    fill(job);
    final candidate = File(responsePath(job, job.chunks.single))
        .readAsStringSync();
    prepare();
    expect(File(runner.manifest).readAsStringSync(), manifest);
    expect(
      File(responsePath(job, job.chunks.single)).readAsStringSync(),
      candidate,
    );
    expect(
      runner.assemble(dryRun: true, generatedAt: stamp).rows.single['status'],
      'readyForReview',
    );
    expect(File(draft()).existsSync(), isFalse);
    expect(File(job.output).existsSync(), isFalse);
  });

  test('T-LC-07 assembly requires every chunk and matching response ID, no partial draft', () {
    prepare();
    expect(runner.assemble().rows.single['status'], 'waitingCandidates');
    final chunk = job.chunks.single;
    writeJson(responsePath(job, chunk), {
      ...response(chunk, fixtureItems()),
      'chunkId': 'wrong',
    });
    expect(runner.assemble().rows.single['code'], 'wrongChunkId');
    expect(File(draft()).existsSync(), isFalse);
    fill(job);
    expect(assemble().length, 64);
  });

  test('T-LC-07 review digest required, dry publish does not mutate, atomic publish then skip', () {
    prepare();
    fill(job);
    final sha = assemble();
    final originalSrt = File(input).readAsBytesSync();
    expect(
      runner
          .assemble(generatedAt: '2026-12-01T01:00:00Z')
          .rows
          .single['sha256'],
      sha,
    );
    expect(runner.publish().rows.single['code'], 'reviewApprovalRequired');
    expect(File(job.output).existsSync(), isFalse);
    expect(
      runner
          .publish(approvals: {job.id: sha}, dryRun: true)
          .rows
          .single['status'],
      'wouldPublish',
    );
    expect(File(job.output).existsSync(), isFalse);
    expect(
      runner.publish(approvals: {job.id: sha}).rows.single['status'],
      'published',
    );
    final output = File(job.output).readAsBytesSync();
    expect(sha256.convert(output).toString(), sha);
    expect(
      const LearningContentValidator().validate(output, source).items.length,
      4,
    );
    expect(File(input).readAsBytesSync(), originalSrt);
    expect(File('${job.output}.lock').existsSync(), isFalse);
    expect(runner.publish().rows.single['status'], 'skippedCurrent');
    expect(
      runner.prepare([input], profile: profile).rows.single['status'],
      'skippedCurrent',
    );
  });

  test('T-LC-07 mutation after approval or source edit cannot publish', () {
    prepare();
    fill(job);
    final sha = assemble();
    File(draft()).writeAsStringSync('\n', mode: FileMode.append);
    expect(
      runner.publish(approvals: {job.id: sha}).rows.single['code'],
      'reviewApprovalRequired',
    );
    File(input).writeAsStringSync('\n', mode: FileMode.append);
    expect(
      runner.publish(approvals: {job.id: sha}).rows.single['code'],
      'sourceOrPlanChanged',
    );
    expect(File(job.output).existsSync(), isFalse);
  });

  test('T-LC-07 existing current different profile needs explicit replacement; invalid is preserved', () {
    File('$fixture.learning.json').copySync(job.output);
    prepare();
    fill(job);
    final sha = assemble();
    final before = File(job.output).readAsBytesSync();
    expect(
      runner.publish(approvals: {job.id: sha}).rows.single['code'],
      'replacementNotAuthorized',
    );
    expect(File(job.output).readAsBytesSync(), before);
    expect(
      runner
          .publish(approvals: {job.id: sha}, replaceExisting: true)
          .rows
          .single['status'],
      'published',
    );
    File(job.output).writeAsStringSync('broken');
    expect(
      runner
          .publish(approvals: {job.id: sha}, replaceExisting: true)
          .rows
          .single['code'],
      'invalidExisting',
    );
    expect(File(job.output).readAsStringSync(), 'broken');
  });

  test('T-LC-07 failure isolation across multiple sources and output lock', () {
    final other = p.join(temp.path, 'other.srt');
    final broken = p.join(temp.path, 'broken.srt');
    File(input).copySync(other);
    File(broken).writeAsStringSync('bad');
    final second = BatchJob.load(other, null, profile);
    final plan = runner.prepare([
      input,
      broken,
      other,
      input,
    ], profile: profile);
    expect(plan.rows.length, 3);
    expect(plan.rows.where((r) => r['status'] == 'failed').length, 1);
    fill(job);
    fill(second);
    File(responsePath(second, second.chunks.single)).writeAsStringSync('bad');
    final result = runner.assemble(generatedAt: stamp);
    expect(result.rows.where((r) => r['status'] == 'readyForReview').length, 1);
    expect(result.rows.where((r) => r['status'] == 'failed').length, 1);
    final sha =
        result.rows.singleWhere((r) => r['jobId'] == job.id)['sha256']
            as String;
    File('${job.output}.lock').writeAsStringSync('busy');
    final blocked = runner.publish(approvals: {job.id: sha});
    expect(
      blocked.rows.singleWhere((r) => r['jobId'] == job.id)['code'],
      'outputLocked',
    );
    expect(File(job.output).existsSync(), isFalse);
    File('${job.output}.lock').deleteSync();
    final published = runner.publish(approvals: {job.id: sha});
    expect(
      published.rows.singleWhere((r) => r['jobId'] == job.id)['status'],
      'published',
    );
    expect(File(second.output).existsSync(), isFalse);
  });
  test('T-LC-07 synthetic news, lecture and debate all round-trip through batch publish', () {
    final samples = asArray(
      jsonDecode(
        File('test/fixtures/learning_content/batch_samples.json')
            .readAsStringSync(),
      ),
    ).map(asObject).toList();
    final inputs = <String>[];
    final jobs = <BatchJob, LearningJson>{};
    for (final sample in samples) {
      final path = p.join(temp.path, '${asString(sample['name'])}.srt');
      File(path).writeAsStringSync(asString(sample['srt']));
      inputs.add(path);
      jobs[BatchJob.load(path, null, profile)] = sample;
    }
    final plan = runner.prepare(inputs, profile: profile);
    expect(plan.rows.length, 3);
    expect(plan.hasErrors, isFalse);
    for (final entry in jobs.entries) {
      final chunk = entry.key.chunks.single;
      writeJson(responsePath(entry.key, chunk), {
        'chunkId': chunk.id,
        'topics': entry.value['topics'],
        'items': entry.value['items'],
      });
    }
    final result = runner.assemble(generatedAt: stamp);
    expect(
      result.rows.every(
        (r) => r['status'] == 'readyForReview' && r['items'] == 4,
      ),
      isTrue,
      reason: result.toJson().toString(),
    );
    final approvals = {
      for (final r in result.rows) asString(r['jobId']): asString(r['sha256']),
    };
    final published = runner.publish(approvals: approvals);
    expect(published.rows.every((r) => r['status'] == 'published'), isTrue);
    for (final job in jobs.keys) {
      final doc = const LearningContentValidator().validate(
        File(job.output).readAsBytesSync(),
        job.source,
      );
      expect(doc.items.length, 4);
      expect(
        doc.items.every((i) => asString(i['explanationZhTw']).isNotEmpty),
        isTrue,
      );
    }
    expect(File(p.join(work, 'prepare-report.json')).existsSync(), isTrue);
    expect(File(p.join(work, 'assemble-report.json')).existsSync(), isTrue);
    expect(File(p.join(work, 'publish-report.json')).existsSync(), isTrue);
    final report = File(p.join(work, 'publish-report.json')).readAsStringSync();
    expect(
      runner
          .publish(dryRun: true)
          .rows
          .every((r) => r['status'] == 'skippedCurrent'),
      isTrue,
    );
    expect(
      File(p.join(work, 'publish-report.json')).readAsStringSync(),
      report,
    );
  });

  test('T-LC-07 refuses symlinked candidate, work path and output', () {
    prepare();
    final outside = File(p.join(temp.path, 'external.json'))
      ..writeAsStringSync('{}');
    final target = responsePath(job, job.chunks.single);
    Link(target).createSync(outside.path);
    expect(runner.assemble().rows.single['code'], 'notRegularFile');
    expect(outside.readAsStringSync(), '{}');
    Link(target).deleteSync();
    fill(job);
    final sha = assemble();
    Link(job.output).createSync(outside.path);
    expect(
      runner
          .publish(approvals: {job.id: sha}, replaceExisting: true)
          .rows
          .single['code'],
      'invalidExisting',
    );
    expect(outside.readAsStringSync(), '{}');
    final alias = p.join(temp.path, 'alias');
    Link(alias).createSync(work);
    expect(
      () => LearningBatchRunner(alias).assemble(),
      throwsA(isA<BatchException>()),
    );
  });
}
