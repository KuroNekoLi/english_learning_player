import 'package:material_ui/material_ui.dart';

import '../core/db/account_scope.dart';
import '../features/library/widgets/cloud_material_retrieval_page.dart';
import '../features/player/player_page.dart';

void openCloudMaterialRetrieval(BuildContext context, AccountScope scope) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/cloud-materials'),
      builder: (_) => CloudMaterialCriteriaPage(
        scope: scope,
        openPlayer: (context, material) {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              settings: RouteSettings(name: '/player/${material.id}'),
              builder: (_) => PlayerPage(material: material),
            ),
          );
        },
      ),
    ),
  );
}
