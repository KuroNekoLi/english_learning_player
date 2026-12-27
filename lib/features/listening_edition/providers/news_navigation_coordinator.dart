import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../library/domain/material_repository.dart';
import '../domain/news_catalog.dart';

typedef OpenArticleCallback =
    Future<void> Function(
      BuildContext context,
      WidgetRef ref,
      Article article, {
      int? index,
      LearningMaterial? material,
      bool replaceRoute,
      bool autoplay,
    });

/// Decouples news sub-pages from `ReaderPage` / `article_player_route.dart`
/// so pages never form circular imports. Overridden at the unified app root.
final openArticleCallbackProvider = Provider<OpenArticleCallback?>(
  (_) => null,
);

Future<void> openArticleViaCoordinator(
  BuildContext context,
  WidgetRef ref,
  Article article, {
  int? index,
  LearningMaterial? material,
  bool replaceRoute = false,
  bool autoplay = false,
}) async {
  final handler = ref.read(openArticleCallbackProvider);
  if (handler == null) return;
  await handler(
    context,
    ref,
    article,
    index: index,
    material: material,
    replaceRoute: replaceRoute,
    autoplay: autoplay,
  );
}
