import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';

import '../../learning/domain/learning_session.dart';

final class SubtitleToolbar extends StatelessWidget {
  const SubtitleToolbar({
    super.key,
    this.showHeading = true,
    required this.visibility,
    required this.onVisibilityChanged,
    required this.onSettings,
  });

  final bool showHeading;
  final SubtitleVisibility visibility;
  final ValueChanged<SubtitleVisibility>? onVisibilityChanged;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(12, showHeading ? 4 : 0, 12, 0),
    child: Wrap(
      alignment: showHeading ? WrapAlignment.spaceBetween : WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 4,
      children: [
        if (showHeading)
          Semantics(
            header: true,
            child: Text('逐句字幕', style: Theme.of(context).textTheme.titleMedium),
          ),
        Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Wrap(
                children: [
                  for (final option in const [
                    (SubtitleVisibility.englishOnly, '英文'),
                    (SubtitleVisibility.chineseOnly, '中文'),
                    (SubtitleVisibility.bilingual, '雙語'),
                  ])
                    Semantics(
                      selected: visibility == option.$1,
                      child: TextButton(
                        onPressed: onVisibilityChanged == null
                            ? null
                            : () => onVisibilityChanged!(option.$1),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          backgroundColor: visibility == option.$1
                              ? EditorialColors.of(context).primary
                                    .withValues(alpha: .13)
                              : null,
                          foregroundColor: visibility == option.$1
                              ? EditorialColors.of(context).primary
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                          textStyle: Theme.of(context).textTheme.labelMedium,
                        ),
                        child: Text(option.$2),
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: '字幕設定',
              style: IconButton.styleFrom(
                minimumSize: const Size(44, 44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              iconSize: 18,
              onPressed: onSettings,
              icon: const Icon(Icons.closed_caption_outlined),
            ),
          ],
        ),
      ],
    ),
  );
}
