import 'dart:async';

import 'package:english_learning_player/features/sync/services/in_flight_sync_pass.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const deadline = Duration(seconds: 2);

  test('subtitle/progress passes join and finish without self-await', () async {
    final passes = <String, Future<void>>{};
    final work = Completer<void>();
    var calls = 0;
    Future<void> action() {
      calls++;
      return work.future;
    }

    final first = joinSyncPass(passes, 'lesson', action);
    final second = joinSyncPass(passes, 'lesson', action);
    expect(identical(first, second), isTrue);
    expect(calls, 1);
    work.complete();
    await Future.wait([first, second]).timeout(deadline);
    expect(passes, isEmpty);
    await joinSyncPass(passes, 'lesson', action).timeout(deadline);
    expect(calls, 2);
    expect(passes, isEmpty);
  });

  test('learning pass completes and preserves its bool result', () async {
    final passes = <String, Future<bool>>{};
    final work = Completer<bool>();
    final first = joinSyncPass(passes, 'lesson', () => work.future);
    final second = joinSyncPass(passes, 'lesson', () async => false);
    expect(identical(first, second), isTrue);
    work.complete(true);
    expect(await first.timeout(deadline), isTrue);
    expect(await second.timeout(deadline), isTrue);
    expect(passes, isEmpty);
    expect(
      await joinSyncPass(passes, 'lesson', () async => false).timeout(deadline),
      isFalse,
    );
    expect(passes, isEmpty);
  });

  test('failed pass settles, removes entry, and permits retry', () async {
    final passes = <String, Future<void>>{};
    final work = Completer<void>();
    final first = joinSyncPass(passes, 'lesson', () => work.future);
    final second = joinSyncPass(passes, 'lesson', () async {});
    final a = expectLater(first.timeout(deadline), throwsStateError);
    final b = expectLater(second.timeout(deadline), throwsStateError);
    work.completeError(StateError('fixture failure'));
    await Future.wait([a, b]);
    expect(passes, isEmpty);
    await joinSyncPass(passes, 'lesson', () async {}).timeout(deadline);
    expect(passes, isEmpty);
  });

  test('independent material passes do not wait on each other', () async {
    final passes = <String, Future<bool>>{};
    final work = Completer<bool>();
    final first = joinSyncPass(passes, 'a', () => work.future);
    final second = joinSyncPass(passes, 'b', () async => true);
    expect(await second.timeout(deadline), isTrue);
    expect(passes.keys, ['a']);
    work.complete(false);
    expect(await first.timeout(deadline), isFalse);
    expect(passes, isEmpty);
  });
}
