import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../domain/cloud_material_criteria.dart';

String cloudDay(DateTime day) =>
    '${day.year}/${day.month.toString().padLeft(2, '0')}/${day.day.toString().padLeft(2, '0')}';
String cloudCriteriaLabel(CloudMaterialCriteria c) => c.startDay == c.endDay
    ? '${cloudDay(c.startDay)}（台灣日期）'
    : '${cloudDay(c.startDay)} – ${cloudDay(c.endDay)}（台灣日期）';
String cloudTimestamp(DateTime instant) {
  final local = instant.toUtc().add(const Duration(hours: 8));
  return '${cloudDay(local)} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

final class CloudRetrievalAccountChanged extends StatelessWidget {
  const CloudRetrievalAccountChanged({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('雲端教材')),
    body: const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text('帳號或本機資料已變更，請返回教材庫重新查詢。'),
      ),
    ),
  );
}

final class CloudRetrievalActionBar extends StatelessWidget {
  const CloudRetrievalActionBar({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Container(
      decoration: BoxDecoration(
        color: EditorialColors.of(context).surface,
        border: Border(
          top: BorderSide(color: EditorialColors.of(context).divider),
        ),
      ),
      padding: const EdgeInsets.all(16),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 868),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    ),
  );
}
