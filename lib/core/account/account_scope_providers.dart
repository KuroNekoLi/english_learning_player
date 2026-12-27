import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'account_scope.dart';

export 'account_scope.dart';

final accountScopeProvider = Provider<AccountScope>(
  (ref) => AccountScope('local-default'),
);

/// Local reset is independent of account identity so it survives sign-out.
final localResetGateProvider = NotifierProvider<LocalResetGate, bool>(
  LocalResetGate.new,
);

final class LocalResetGate extends Notifier<bool> {
  @override
  bool build() => false;

  void setBusy(bool busy) => state = busy;
}
