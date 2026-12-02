import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../domain/personal_learning.dart';

final class PersonalLearningSettings extends StatefulWidget {
  const PersonalLearningSettings({
    super.key,
    required this.state,
    required this.unlocated,
    required this.onSave,
    required this.authorized,
  });
  final PersonalLearningSnapshot state;
  final List<PersonalLearningEntry> unlocated;
  final Future<void> Function(LearnerProfile) onSave;
  final bool Function() authorized;
  @override
  State<PersonalLearningSettings> createState() => _SettingsState();
}

final class _SettingsState extends State<PersonalLearningSettings> {
  late LearnerCefr? _level = widget.state.profile.level;
  late bool _recommended = widget.state.profile.recommended;
  bool _busy = false;
  String? _error;
  Future<void> _save() async {
    if (_busy || !widget.state.canEdit || !widget.authorized()) return;
    setState(() => _busy = true);
    try {
      await widget.onSave(
        LearnerProfile(level: _level, recommended: _recommended),
      );
      if (mounted && widget.authorized()) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) setState(() => _error = '無法儲存個人學習設定，請重試。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.state.canEdit && !_busy && widget.authorized();
    return AlertDialog(
      title: const Text('個人化學習'),
      content: SizedBox(
        width: EditorialSize.readerMin,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('自行設定目前學習程度（非正式能力測驗）。教材等級為 AI 估計。'),
              const SizedBox(height: EditorialSpacing.sm),
              DropdownButtonFormField<String>(
                key: const ValueKey('learner-cefr'),
                initialValue: _level?.name ?? 'none',
                isExpanded: true,
                decoration: const InputDecoration(labelText: '我的 CEFR 程度'),
                items: [
                  const DropdownMenuItem(value: 'none', child: Text('尚未設定')),
                  for (final level in LearnerCefr.values)
                    DropdownMenuItem(
                      value: level.name,
                      child: Text(level.name.toUpperCase()),
                    ),
                ],
                onChanged: enabled
                    ? (level) => setState(() {
                        _level = level == null || level == 'none'
                            ? null
                            : LearnerCefr.values.byName(level);
                        if (_level != null) _recommended = true;
                      })
                    : null,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('依程度與學習狀態推薦排序'),
                subtitle: const Text('待複習優先，再依程度接近度；已掌握排後。不隱藏任何教材。'),
                value: _recommended,
                onChanged: enabled
                    ? (v) => setState(() => _recommended = v)
                    : null,
              ),
              const Text('個人學習狀態僅儲存在此裝置的帳號資料庫，尚未跨裝置同步。'),
              if (!widget.state.canEdit) const Text('唯讀帳號，無法修改。'),
              if (widget.unlocated.isNotEmpty) ...[
                const Divider(),
                Text(
                  '待定位的學習紀錄（${widget.unlocated.length}）',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const Text('原有學習重點已不在目前版本，紀錄仍保留；不會猜測對應新項目。'),
                for (final entry in widget.unlocated)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: EditorialSpacing.xs,
                    ),
                    child: Text(
                      '${entry.title} · ${entry.status.label}${entry.saved ? ' · 已收藏' : ''}\n${entry.meaning}',
                    ),
                  ),
              ],
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('關閉'),
        ),
        if (widget.state.canEdit)
          FilledButton(
            onPressed: enabled ? _save : null,
            child: Text(_busy ? '儲存中…' : '儲存設定'),
          ),
      ],
    );
  }
}
