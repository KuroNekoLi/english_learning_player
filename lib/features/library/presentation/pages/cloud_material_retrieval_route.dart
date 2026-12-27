import 'package:material_ui/material_ui.dart';

import '../../../../core/account/account_scope.dart';
import '../../../player/player_page.dart';
import '../../domain/material_repository.dart';
import '../../widgets/cloud_material_retrieval_page.dart';

void openCloudMaterialRetrieval(BuildContext context, AccountScope scope) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/cloud-materials'),
      builder: (_) => CloudMaterialCriteriaPage(
        scope: scope,
        openPlayer: openCloudMaterialPlayer,
      ),
    ),
  );
}

void openCloudMaterialPlayer(BuildContext context, LearningMaterial material) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      settings: RouteSettings(name: '/player/${material.id}'),
      builder: (_) => PlayerPage(material: material),
    ),
  );
}
