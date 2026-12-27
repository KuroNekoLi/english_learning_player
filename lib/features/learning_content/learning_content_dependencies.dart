import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/account_database_providers.dart';
import '../../core/account/account_scope_providers.dart';
import 'data/sqlite_learning_content_repository.dart';
import 'domain/learning_content_repository.dart';

final learningContentRepositoryProvider =
    FutureProvider.autoDispose<LearningContentRepository>((ref) async {
      final scope = ref.watch(accountScopeProvider);
      final database = await ref.watch(localDatabaseProvider.future);
      if (!ref.mounted) throw StateError('The selected account has changed.');
      return SqliteLearningContentRepository(
        scope: scope,
        database: database,
        isCurrent: () {
          if (!ref.mounted) return false;
          final current = ref.read(accountScopeProvider);
          return current.ownerId == scope.ownerId &&
              current.cloudUid == scope.cloudUid;
        },
      );
    }, retry: (_, _) => null);
