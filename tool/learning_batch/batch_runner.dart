import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_schema.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_source.dart';

import 'batch_contract.dart';

const _validator = LearningContentValidator();
final _hex = RegExp(r'^[a-f0-9]{64}$');
String _digest(List<int> bytes) => sha256.convert(bytes).toString();
List<int> _json(Object? value) => utf8.encode(
  '${const JsonEncoder.withIndent("  ").convert(canonical(value))}\n',
);
String _absolute(String path) => p.normalize(p.absolute(path));
File _file(String path) => File(path);
String _safeCode(Object error) => switch (error) {
  BatchException e => e.code,
  LearningValidationException e => e.code,
  FileSystemException _ => 'filesystemError',
  FormatException _ => 'invalidFormat',
  _ => 'invalidInput',
};

List<int> _read(String path, int max) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    batchFail('notRegularFile');
  }
  final file = _file(path);
  if (file.lengthSync() > max) batchFail('inputLimit');
  final bytes = file.readAsBytesSync();
  if (bytes.length > max) batchFail('inputLimit');
  return bytes;
}

LearningJson _readObject(String path, [int max = maxLearningBytes]) =>
    asObject(jsonDecode(utf8.decode(_read(path, max), allowMalformed: false)));

/// Same-volume atomic rename. A cooperating writer holds an exclusive lock
/// around source/output checks. Never follow a symlink at the target.
void _atomic(String target, List<int> bytes) {
  final type = FileSystemEntity.typeSync(target, followLinks: false);
  if (type != FileSystemEntityType.notFound &&
      type != FileSystemEntityType.file) {
    batchFail('unsafeTarget');
  }
  final temp = Directory(p.dirname(target)).createTempSync('.learning-tmp-');
  try {
    final staged = File(p.join(temp.path, 'payload'));
    staged.writeAsBytesSync(bytes, flush: true);
    staged.renameSync(target);
  } finally {
    temp.deleteSync(recursive: true);
  }
}

T _locked<T>(String target, T Function() action) {
  final lock = File('$target.lock');
  try {
    lock.createSync(exclusive: true);
  } on FileSystemException {
    batchFail('outputLocked');
  }
  try {
    return action();
  } finally {
    lock.deleteSync();
  }
}

void _sameOrWrite(String path, List<int> bytes) {
  if (FileSystemEntity.typeSync(path, followLinks: false) ==
      FileSystemEntityType.notFound) {
    _atomic(path, bytes);
    return;
  }
  if (_digest(_read(path, 16 * 1024 * 1024)) != _digest(bytes)) {
    batchFail('workFileConflict');
  }
}

final class BatchJob {
  BatchJob._(
    this.input,
    this.chinese,
    this.profile,
    this.source,
    this.inputHash,
    this.chineseHash,
    this.id,
    this.chunks,
  );
  final String input;
  final String? chinese;
  final BatchProfile profile;
  final LearningSource source;
  final String inputHash;
  final String? chineseHash;
  final String id;
  final List<BatchChunk> chunks;
  String get output => p.setExtension(input, '.learning.json');

  factory BatchJob.load(String input, String? chinese, BatchProfile profile) {
    input = _absolute(input);
    chinese = chinese == null ? null : _absolute(chinese);
    if (p.extension(input).toLowerCase() != '.srt' ||
        (chinese != null &&
            (p.extension(chinese).toLowerCase() != '.srt' ||
                chinese == input))) {
      batchFail('expectedSrt');
    }
    final bytes = _read(input, maxBatchSourceBytes);
    final zh = chinese == null ? null : _read(chinese, maxBatchSourceBytes);
    input = File(input).resolveSymbolicLinksSync();
    chinese = chinese == null ? null : File(chinese).resolveSymbolicLinksSync();
    if (input == chinese) batchFail('expectedSrt');
    final source = LearningSource.fromSrt(bytes, chineseBytes: zh);
    final inputHash = _digest(bytes),
        chineseHash = zh == null ? null : _digest(zh);
    final id = learningHash([
      'learning-batch-job-v1',
      input,
      chinese,
      inputHash,
      chineseHash,
      canonical(profile.identity),
    ]);
    return BatchJob._(
      input,
      chinese,
      profile,
      source,
      inputHash,
      chineseHash,
      id,
      makeChunks(source, id),
    );
  }

  LearningJson toJson() => {
    'jobId': id,
    'input': input,
    'chinese': ?chinese,
    'output': output,
    'inputHash': inputHash,
    'chineseHash': ?chineseHash,
    'profile': profile.identity,
    'chunks': [for (final c in chunks) c.id],
  };

  factory BatchJob.fromManifest(LearningJson raw) {
    final config = asObject(raw['profile']);
    final profile = BatchProfile(
      analysisProfile: asString(config['analysisProfile']),
      modelId: config['modelId'] as String?,
    );
    final job = BatchJob.load(
      asString(raw['input']),
      raw['chinese'] as String?,
      profile,
    );
    if (jsonEncode(canonical(job.toJson())) != jsonEncode(canonical(raw))) {
      batchFail('sourceOrPlanChanged');
    }
    return job;
  }

  String existingStatus() {
    final type = FileSystemEntity.typeSync(output, followLinks: false);
    if (type == FileSystemEntityType.notFound) return 'absent';
    if (type != FileSystemEntityType.file) return 'invalidExisting';
    try {
      final bytes = _read(output, maxLearningBytes);
      final json = _validator.decode(bytes);
      final freshness = _validator.freshness(json, source);
      if (freshness != LearningFreshness.current) return freshness.name;
      _validator.validate(bytes, source);
      return profile.matches(asObject(json['generation']))
          ? 'current'
          : 'differentGeneration';
    } catch (_) {
      return 'invalidExisting';
    }
  }
}

final class BatchReport {
  BatchReport(this.rows);
  final List<LearningJson> rows;
  bool get hasErrors =>
      rows.any((r) => r['status'] == 'failed' || r['status'] == 'blocked');
  LearningJson toJson() => {'jobs': rows, 'hasErrors': hasErrors};
}

/// Local-only runner. No network, process invocation, API secrets or database.
/// Candidate response files are untrusted data, not filesystem instructions.
final class LearningBatchRunner {
  LearningBatchRunner(String work) : work = _absolute(work);
  final String work;
  String get manifest => p.join(work, 'manifest.json');
  String _jobDir(String id) {
    if (!_hex.hasMatch(id)) batchFail('invalidJobId');
    final path = p.join(work, id);
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      batchFail('unsafeWorkDirectory');
    }
    if (type == FileSystemEntityType.directory &&
        !p.isWithin(
          Directory(work).resolveSymbolicLinksSync(),
          Directory(path).resolveSymbolicLinksSync(),
        )) {
      batchFail('unsafeWorkDirectory');
    }
    return path;
  }

  String _draft(String id) => p.join(_jobDir(id), 'review.learning.json');
  String _response(String id, String chunk) =>
      p.join(_jobDir(id), '$chunk.response.json');
  void _checkWork({bool create = false}) {
    // Resolve the nearest existing parent before creating anything.
    final root = Directory.current.resolveSymbolicLinksSync();
    var parent = work;
    while (FileSystemEntity.typeSync(parent, followLinks: false) ==
        FileSystemEntityType.notFound) {
      final next = p.dirname(parent);
      if (next == parent) batchFail('unsafeWorkDirectory');
      parent = next;
    }
    if (FileSystemEntity.typeSync(parent, followLinks: false) !=
        FileSystemEntityType.directory) {
      batchFail('unsafeWorkDirectory');
    }
    final actual = p.normalize(
      p.join(
        Directory(parent).resolveSymbolicLinksSync(),
        p.relative(work, from: parent),
      ),
    );
    if (p.equals(root, actual) || p.isWithin(root, actual)) {
      batchFail('workMustBeOutsideProject');
    }
    if (create) Directory(work).createSync(recursive: true);
    if (!Directory(work).existsSync()) batchFail('missingWorkDirectory');
  }

  BatchReport _report(String stage, List<LearningJson> rows, bool dryRun) {
    final report = BatchReport(rows);
    if (!dryRun) {
      final target = p.join(work, '$stage-report.json');
      _locked(target, () => _atomic(target, _json(report.toJson())));
    }
    return report;
  }

  BatchReport prepare(
    List<String> inputs, {
    String? chinese,
    BatchProfile? profile,
    bool dryRun = false,
  }) {
    if (inputs.isEmpty ||
        inputs.length > 500 ||
        (chinese != null && inputs.length != 1)) {
      batchFail('invalidInputs');
    }
    if (!dryRun) _checkWork(create: true);
    final config = profile ?? BatchProfile();
    final jobs = <LearningJson>[], rows = <LearningJson>[];
    final paths = inputs.map(_absolute).toSet().toList()..sort();
    final seenJobs = <String>{};
    if (!dryRun) {
      final schema = asObject(jsonDecode(learningSchemaJson));
      _sameOrWrite(
        p.join(work, 'candidate-contract.json'),
        _json(candidateContract(schema)),
      );
    }
    for (final input in paths) {
      try {
        final job = BatchJob.load(input, chinese, config);
        if (!seenJobs.add(job.id)) continue;
        final existing = job.existingStatus();
        jobs.add(job.toJson());
        if (existing == 'current') {
          rows.add({
            'jobId': job.id,
            'status': 'skippedCurrent',
            'chunks': job.chunks.length,
          });
          continue;
        }
        if (existing == 'invalidExisting') {
          rows.add({'jobId': job.id, 'status': 'blocked', 'code': existing});
          continue;
        }
        if (!dryRun) {
          final directory = Directory(_jobDir(job.id));
          directory.createSync(recursive: true);
          if (!p.isWithin(
            Directory(work).resolveSymbolicLinksSync(),
            directory.resolveSymbolicLinksSync(),
          )) {
            batchFail('unsafeWorkDirectory');
          }
          for (final chunk in job.chunks) {
            _sameOrWrite(
              p.join(directory.path, '${chunk.id}.request.json'),
              _json(chunk.request()),
            );
          }
        }
        rows.add({
          'jobId': job.id,
          'status': 'prepared',
          'existing': existing,
          'chunks': job.chunks.length,
        });
      } catch (error) {
        rows.add({
          'input': input,
          'status': 'failed',
          'code': _safeCode(error),
        });
      }
    }
    if (!dryRun) {
      _locked(
        manifest,
        () => _atomic(manifest, _json({'version': 1, 'jobs': jobs})),
      );
    }
    return _report('prepare', rows, dryRun);
  }

  List<Object?> _jobs() {
    _checkWork();
    final data = _readObject(manifest, 16 * 1024 * 1024);
    closed(data, {'version', 'jobs'});
    if (data['version'] != 1) batchFail('manifestVersion');
    return asArray(data['jobs']);
  }

  BatchReport assemble({String? generatedAt, bool dryRun = false}) {
    final rows = <LearningJson>[];
    for (final raw in _jobs()) {
      String? id;
      try {
        final record = asObject(raw);
        id = asString(record['jobId']);
        final job = BatchJob.fromManifest(record);
        final existing = job.existingStatus();
        if (existing == 'current') {
          rows.add({'jobId': id, 'status': 'skippedCurrent'});
          continue;
        }
        if (existing == 'invalidExisting') {
          rows.add({'jobId': id, 'status': 'blocked', 'code': existing});
          continue;
        }
        final missing = job.chunks
            .where(
              (c) =>
                  FileSystemEntity.typeSync(
                    _response(id!, c.id),
                    followLinks: false,
                  ) ==
                  FileSystemEntityType.notFound,
            )
            .length;
        if (missing > 0) {
          rows.add({
            'jobId': id,
            'status': 'waitingCandidates',
            'missing': missing,
          });
          continue;
        }
        final responses = <String, LearningJson>{};
        var responseBytes = 0;
        for (final chunk in job.chunks) {
          final bytes = _read(_response(id, chunk.id), maxLearningBytes);
          responseBytes += bytes.length;
          if (responseBytes > 8 * 1024 * 1024) {
            batchFail('aggregateCandidateLimit');
          }
          responses[chunk.id] = asObject(
            jsonDecode(utf8.decode(bytes, allowMalformed: false)),
          );
        }
        final now = generatedAt ?? DateTime.now().toUtc().toIso8601String();
        // Reuse an identical reviewed draft with its original timestamp.
        final draft = _draft(id);
        String? oldTime;
        try {
          oldTime =
              asObject(
                    _validator.decode(
                      _read(draft, maxLearningBytes),
                    )['generation'],
                  )['generatedAt']
                  as String?;
        } catch (_) {}
        var assembled = assembleBatch(
          source: job.source,
          chunks: job.chunks,
          responses: responses,
          profile: job.profile,
          generatedAt: oldTime ?? now,
        );
        var bytes = _json(assembled.json);
        if (oldTime != null &&
            _digest(_read(draft, maxLearningBytes)) != _digest(bytes)) {
          assembled = assembleBatch(
            source: job.source,
            chunks: job.chunks,
            responses: responses,
            profile: job.profile,
            generatedAt: now,
          );
          bytes = _json(assembled.json);
        }
        // Pretty-printed portable sidecar must obey the same byte limit.
        _validator.validate(bytes, job.source);
        if (!dryRun) {
          _locked(draft, () {
            if (FileSystemEntity.typeSync(draft, followLinks: false) ==
                    FileSystemEntityType.notFound ||
                _digest(_read(draft, maxLearningBytes)) != _digest(bytes)) {
              _atomic(draft, bytes);
            }
          });
        }
        rows.add({
          'jobId': id,
          'status': 'readyForReview',
          'sha256': _digest(bytes),
          'items': assembled.items.length,
          'chunks': job.chunks.length,
        });
      } catch (error) {
        rows.add({'jobId': id, 'status': 'failed', 'code': _safeCode(error)});
      }
    }
    return _report('assemble', rows, dryRun);
  }

  BatchReport publish({
    Map<String, String> approvals = const {},
    bool replaceExisting = false,
    bool dryRun = false,
  }) {
    final rows = <LearningJson>[];
    for (final raw in _jobs()) {
      String? id;
      try {
        final record = asObject(raw);
        id = asString(record['jobId']);
        final job = BatchJob.fromManifest(record);
        final root = Directory.current.resolveSymbolicLinksSync();
        if (p.isWithin(root, job.output)) {
          batchFail('outputMustBeOutsideProject');
        }
        LearningJson action() {
          final fresh = BatchJob.fromManifest(record);
          final existing = fresh.existingStatus();
          if (existing == 'current') {
            return {'jobId': fresh.id, 'status': 'skippedCurrent'};
          }
          if (existing == 'invalidExisting') {
            return {'jobId': fresh.id, 'status': 'blocked', 'code': existing};
          }
          if (existing != 'absent' && !replaceExisting) {
            return {
              'jobId': fresh.id,
              'status': 'blocked',
              'code': 'replacementNotAuthorized',
              'existing': existing,
            };
          }
          final bytes = _read(_draft(fresh.id), maxLearningBytes);
          final document = _validator.validate(bytes, fresh.source);
          if (!fresh.profile.matches(asObject(document.json['generation']))) {
            batchFail('generationMismatch');
          }
          if (asObject(document.json['source'])['originalBytesHash'] !=
              fresh.source.originalBytesHash) {
            batchFail('sourceProvenanceMismatch');
          }
          final sha = _digest(bytes);
          if (approvals[fresh.id] != sha) {
            return {
              'jobId': fresh.id,
              'status': 'blocked',
              'code': 'reviewApprovalRequired',
              'sha256': sha,
            };
          }
          // Recheck the source after validation and immediately before publish.
          BatchJob.fromManifest(record);
          if (!dryRun) _atomic(fresh.output, bytes);
          return {
            'jobId': fresh.id,
            'status': dryRun ? 'wouldPublish' : 'published',
            'sha256': sha,
            'items': document.items.length,
          };
        }

        rows.add(dryRun ? action() : _locked(job.output, action));
      } catch (error) {
        rows.add({'jobId': id, 'status': 'failed', 'code': _safeCode(error)});
      }
    }
    return _report('publish', rows, dryRun);
  }
}
