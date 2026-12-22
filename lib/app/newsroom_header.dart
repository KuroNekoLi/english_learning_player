import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/design_system/theme_preference.dart';
import '../features/listening_edition/edition_widgets.dart';

const destinations = [
  (icon: Icons.newspaper_outlined, label: '今日'),
  (icon: Icons.podcasts, label: 'Podcast'),
  (icon: Icons.manage_search_rounded, label: '查句'),
  (icon: Icons.bookmarks_outlined, label: '複習'),
  (icon: Icons.person_outline_rounded, label: '我的'),
];

class NewsroomHeader extends ConsumerWidget {
  const NewsroomHeader({
    super.key,
    required this.compact,
    required this.selected,
    required this.select,
  });
  final bool compact;
  final int selected;
  final ValueChanged<int> select;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final small = compact;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final brand = InkWell(
      onTap: () => select(0),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final h in [10.0, 22.0, 31.0, 18.0, 9.0])
            Container(
              width: 3.5,
              height: h,
              margin: const EdgeInsets.only(right: 3),
              decoration: BoxDecoration(
                color: context.ink.primary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          const SizedBox(width: 7),
          Text(
            'ELP',
            style: context
                .serif(small ? 30 : 35)
                .copyWith(
                  color: context.ink.primary,
                  fontWeight: FontWeight.bold,
                ),
          ),
          const SizedBox(width: 10),
          Text(
            'Newsroom',
            style: context
                .serif(small ? 22 : 25)
                .copyWith(fontStyle: FontStyle.italic),
          ),
        ],
      ),
    );

    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!compact) ...[
          ModeButton('我的', selected >= 4, () => select(4)),
          const SizedBox(width: 14),
          SizedBox(
            height: 20,
            child: VerticalDivider(width: 1, color: context.ink.divider),
          ),
          const SizedBox(width: 12),
        ],
        IconButton(
          tooltip: dark ? '切換淺色' : '切換深色',
          icon: Icon(
            dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
          ),
          onPressed: () async {
            try {
              await ref
                  .read(themePreferenceProvider.notifier)
                  .select(dark ? ThemeMode.light : ThemeMode.dark);
            } catch (_) {
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('無法儲存外觀設定')));
              }
            }
          },
        ),
      ],
    );

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1192),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.symmetric(vertical: compact ? 3 : 12),
                child: Row(
                  children: [
                    if (compact)
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FittedBox(fit: BoxFit.scaleDown, child: brand),
                        ),
                      )
                    else
                      brand,
                    if (!compact) ...[
                      const Spacer(),
                      for (final (i, label) in [
                        '今日新聞',
                        'Podcast',
                        '跨篇查句',
                        '我的複習',
                      ].indexed)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: ModeButton(
                            label,
                            selected == i,
                            () => select(i),
                          ),
                        ),
                      const Spacer(),
                    ],
                    actions,
                  ],
                ),
              ),
              Divider(height: 1, color: context.ink.textPrimary),
            ],
          ),
        ),
      ),
    );
  }
}
