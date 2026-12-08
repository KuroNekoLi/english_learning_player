import 'dart:async';

import 'package:english_learning_player/features/library/services/material_import_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sidecar import blocks identity adoption until it finishes', () async {
    final gate = MaterialImportGate();
    final wait = Completer<void>();
    final importing = gate.importing(() => wait.future);
    expect(
      await gate.reconcileIfIdle(() async => fail('must not merge')),
      isNull,
    );
    wait.complete();
    await importing;
    expect(await gate.reconcileIfIdle(() async => true), isTrue);
  });

  test(
    'import starts only after short reconciliation finishes, even on error',
    () async {
      final gate = MaterialImportGate();
      final wait = Completer<void>();
      final merging = gate.reconcileIfIdle(() => wait.future);
      final checked = expectLater(merging, throwsStateError);
      var imported = false;
      final importing = gate.importing(() async {
        imported = true;
      });
      expect(imported, false);
      wait.completeError(StateError('fixture'));
      await checked;
      await importing;
      expect(imported, true);
      expect(await gate.reconcileIfIdle(() async => true), isTrue);
    },
  );
}
