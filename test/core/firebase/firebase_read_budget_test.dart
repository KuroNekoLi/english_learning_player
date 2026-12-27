import 'dart:convert';
import 'dart:io';

import 'package:english_learning_player/core/firebase/firebase_http.dart';

import 'package:english_learning_player/core/firebase/firebase_read_budget.dart';
import 'package:english_learning_player/core/firebase/firebase_sync_log.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final root = Uri.https(
    'firestore.googleapis.com',
    '/v1/projects/test/databases/(default)/documents/users/owner',
  );
  final document = root.replace(path: '${root.path}/materials/one');
  final collection = root.replace(
    path: '${root.path}/materials',
    queryParameters: {'pageSize': '100'},
  );
  final query = root.replace(
    path: '${root.path}/syncV2/catalogEvents:runQuery',
  );
  List<int> queryBytes(int limit) => utf8.encode(
    jsonEncode({
      'structuredQuery': {'limit': limit},
    }),
  );
  final stopped = throwsA(
    isA<SyncFailure>().having(
      (error) => error.code,
      'code',
      FirebaseReadBudget.exhaustedCode,
    ),
  );

  test(
    'reservation is bounded before HTTP dispatch and remains stopped',
    () async {
      final budget = FirebaseReadBudget(maxReservedReads: 601, maxRequests: 5);
      await FirebaseReadBudget.run('automatic', () async {
        FirebaseSyncLog.request('GET', document);
        FirebaseSyncLog.request('GET', collection);
        FirebaseSyncLog.request('POST', query, bytes: queryBytes(500));
        expect(budget.reservedReads, 601);
        expect(budget.requests, 3);
        expect(() => FirebaseSyncLog.request('GET', document), stopped);
        expect(budget.exhausted, true);
        expect(() => FirebaseSyncLog.request('GET', document), stopped);
        expect(budget.requests, 3);
      }, budget: budget);
      expect(FirebaseReadBudget.current, isNull);
    },
  );

  test('request count also bounds many single-document reads', () async {
    final budget = FirebaseReadBudget(maxReservedReads: 100, maxRequests: 2);
    await FirebaseReadBudget.run('automatic', () async {
      FirebaseSyncLog.request('GET', document);
      FirebaseSyncLog.request('GET', document);
      expect(() => FirebaseSyncLog.request('GET', document), stopped);
      expect(budget.reservedReads, 2);
    }, budget: budget);
  });

  test(
    'nested refresh inherits shared budget and cannot reset the cap',
    () async {
      final budget = FirebaseReadBudget(maxReservedReads: 1, maxRequests: 1);
      await FirebaseReadBudget.run('automatic', () async {
        FirebaseSyncLog.request('GET', document);
        await FirebaseReadBudget.run('manual', () async {
          expect(FirebaseReadBudget.current, same(budget));
          expect(() => FirebaseSyncLog.request('GET', document), stopped);
        });
      }, budget: budget);
      await FirebaseReadBudget.run('manual', () async {
        expect(FirebaseReadBudget.current!.maxReservedReads, 5000);
        FirebaseSyncLog.request('GET', document);
      });
    },
  );

  test('unbounded collection and query fail closed', () async {
    await FirebaseReadBudget.run('automatic', () async {
      expect(
        () => FirebaseSyncLog.request(
          'GET',
          collection.replace(queryParameters: {}),
        ),
        stopped,
      );
      expect(FirebaseReadBudget.current!.requests, 0);
    });
    await FirebaseReadBudget.run('automatic', () async {
      expect(
        () => FirebaseSyncLog.request(
          'POST',
          query,
          bytes: utf8.encode('{"structuredQuery":{}}'),
        ),
        stopped,
      );
      expect(FirebaseReadBudget.current!.requests, 0);
    });
  });

  test(
    'writes and storage range requests do not consume read budget',
    () async {
      await FirebaseReadBudget.run('automatic', () async {
        FirebaseSyncLog.request('PATCH', document);
        FirebaseSyncLog.request(
          'GET',
          Uri.https('storage.googleapis.com', '/bucket/object'),
        );
        expect(FirebaseReadBudget.current!.reservedReads, 0);
        expect(FirebaseReadBudget.current!.requests, 0);
      });
    },
  );

  test(
    'native HTTP blocks budget exhaustion before server receives request',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final http = createFirebaseHttp();
      addTearDown(() async {
        http.close();
        await server.close(force: true);
      });
      var received = 0;
      server.listen((request) async {
        received++;
        request.response.write('{}');
        await request.response.close();
      });
      final uri = document.replace(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
      );
      final budget = FirebaseReadBudget(maxReservedReads: 1, maxRequests: 1);
      await FirebaseReadBudget.run('automatic', () async {
        final response = await http.send('GET', uri);
        await response.body.drain<void>();
        await expectLater(http.send('GET', uri), stopped);
      }, budget: budget);
      expect(received, 1);
    },
  );

  test(
    'circuit stays open until cooldown and resets only for account change',
    () {
      final circuit = FirebaseReadCircuit();
      final now = DateTime.utc(2026, 12, 9);
      expect(circuit.isOpen(now), false);
      circuit.recordExhaustion(now);
      expect(
        circuit.isOpen(now.add(const Duration(minutes: 14, seconds: 59))),
        true,
      );
      expect(circuit.isOpen(now.add(const Duration(minutes: 15))), false);
      circuit.recordExhaustion(now);
      circuit.resetForAccount();
      expect(circuit.isOpen(now), false);
    },
  );

  test('parallel runs have isolated reservations', () async {
    final a = FirebaseReadBudget(maxReservedReads: 1, maxRequests: 1);
    final b = FirebaseReadBudget(maxReservedReads: 2, maxRequests: 2);
    await Future.wait([
      FirebaseReadBudget.run('automatic', () async {
        FirebaseSyncLog.request('GET', document);
        await Future<void>.delayed(Duration.zero);
        expect(FirebaseReadBudget.current, same(a));
        expect(() => FirebaseSyncLog.request('GET', document), stopped);
      }, budget: a),
      FirebaseReadBudget.run('automatic', () async {
        FirebaseSyncLog.request('GET', document);
        await Future<void>.delayed(Duration.zero);
        expect(FirebaseReadBudget.current, same(b));
        FirebaseSyncLog.request('GET', document);
        expect(b.exhausted, false);
      }, budget: b),
    ]);
  });
}
