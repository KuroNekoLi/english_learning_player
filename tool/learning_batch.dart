import 'dart:convert';
import 'dart:io';

import 'learning_batch/batch_contract.dart';
import 'learning_batch/batch_runner.dart';

const usage = '''
Local CodePilot learning-content batch (no network)
  dart run tool/learning_batch.dart prepare --work DIR --srt FILE [--srt FILE ...]
      [--chinese FILE] [--profile NAME] [--model-id NAME] [--dry-run]
  dart run tool/learning_batch.dart assemble --work DIR [--generated-at UTC] [--dry-run]
  dart run tool/learning_batch.dart publish --work DIR --approve JOB=SHA256 [...]
      [--replace-existing] [--dry-run]

Use absolute paths or paths relative to the project root. Work directory must
be outside the project; never commit private requests or response files.
prepare writes manifest/request/contract, assemble validates draft, publish
requires the exact reviewed draft digest; invalid existing sidecars are preserved.
''';

void main(List<String> args) {
  try {
    if (args.isEmpty || args.first == '--help') {
      stdout.write(usage);
      return;
    }
    final command = args.first;
    const flags = {'--dry-run', '--replace-existing'};
    final allowed = switch (command) {
      'prepare' => {
        '--work',
        '--srt',
        '--chinese',
        '--profile',
        '--model-id',
        '--dry-run',
      },
      'assemble' => {'--work', '--generated-at', '--dry-run'},
      'publish' => {'--work', '--approve', '--replace-existing', '--dry-run'},
      _ => batchFail('unknownCommand'),
    };
    final values = <String, List<String>>{};
    for (var i = 1; i < args.length; i++) {
      final key = args[i];
      if (!allowed.contains(key)) batchFail('unknownOption');
      if (flags.contains(key)) {
        values[key] = ['true'];
        continue;
      }
      if (i + 1 >= args.length || args[i + 1].startsWith('--')) {
        batchFail('missingOptionValue');
      }
      values.putIfAbsent(key, () => []).add(args[++i]);
    }
    String? single(String key) {
      final v = values[key];
      if (v == null) return null;
      if (v.length != 1) batchFail('duplicateOption');
      return v.single;
    }

    final work = single('--work') ?? batchFail('missingWork');
    final runner = LearningBatchRunner(work);
    final dry = values.containsKey('--dry-run');
    final approvals = <String, String>{};
    final digest = RegExp(r'^[a-f0-9]{64}$');
    for (final entry in values['--approve'] ?? const <String>[]) {
      final split = entry.split('=');
      if (split.length != 2 ||
          !digest.hasMatch(split[0]) ||
          !digest.hasMatch(split[1]) ||
          approvals.containsKey(split[0])) {
        batchFail('invalidApproval');
      }
      approvals[split[0]] = split[1];
    }
    final report = switch (command) {
      'prepare' => runner.prepare(
        values['--srt'] ?? [],
        chinese: single('--chinese'),
        profile: BatchProfile(
          analysisProfile: single('--profile') ?? 'general',
          modelId: single('--model-id'),
        ),
        dryRun: dry,
      ),
      'assemble' => runner.assemble(
        generatedAt: single('--generated-at'),
        dryRun: dry,
      ),
      'publish' => runner.publish(
        approvals: approvals,
        replaceExisting: values.containsKey('--replace-existing'),
        dryRun: dry,
      ),
      _ => batchFail('unknownCommand'),
    };
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(report.toJson()));
    if (report.hasErrors) exitCode = 1;
  } on BatchException catch (e) {
    stderr.writeln(e.code);
    exitCode = 2;
  } catch (_) {
    stderr.writeln('batchCommandFailed');
    exitCode = 2;
  }
}
