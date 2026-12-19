import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/design_system/theme_preference.dart';
import '../features/listening_edition/edition_widgets.dart';

const destinations = [
  (icon: Icons.newspaper_outlined, label: '選讀'),
  (icon: Icons.library_books_outlined, label: '教材庫'),
  (icon: Icons.cloud_outlined, label: '雲端教材'),
  (icon: Icons.book_outlined, label: '單字庫'),
  (icon: Icons.settings_outlined, label: '設定'),
];

class NewsroomHeader extends ConsumerWidget {
  const NewsroomHeader({
    super.key,
    required this.compact,
    required this.selected,
    required this.section,
    required this.select,
  });
  final bool compact;
  final int selected, section;
  final void Function(int, [int?]) select;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final small = compact;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final brand = InkWell(
      onTap: () => select(0, 0),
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

    final nav = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, label) in ['新聞', 'Podcast', '跨篇查句', '我的複習'].indexed)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: small ? 2 : 6),
            child: ModeButton(
              label,
              selected == 0 && section == i,
              () => select(0, i),
            ),
          ),
      ],
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!small)
          for (final (i, entry) in destinations.indexed.skip(1))
            IconButton(
              tooltip: entry.label,
              isSelected: selected == i,
              selectedIcon: Icon(entry.icon, color: context.ink.onPrimary),
              style: selected == i
                  ? IconButton.styleFrom(backgroundColor: context.ink.primary)
                  : null,
              icon: Icon(entry.icon),
              onPressed: () => select(i),
            ),
        IconButton(
          tooltip: '匯入字幕',
          icon: const Icon(Icons.upload_file_outlined),
          onPressed: () => select(0, 4),
        ),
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
    final short = MediaQuery.sizeOf(context).height < 500;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1192),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.symmetric(vertical: small ? 2 : 12),
                child: Row(
                  children: [
                    if (small)
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FittedBox(fit: BoxFit.scaleDown, child: brand),
                        ),
                      )
                    else
                      brand,
                    if (!small ||
                        (short &&
                            selected == 0 &&
                            MediaQuery.sizeOf(context).width > 720 &&
                            !context.largeType)) ...[
                      const Spacer(),
                      nav,
                    ],
                    if (!small) const Spacer(),
                    actions,
                  ],
                ),
              ),
              if (small &&
                  selected == 0 &&
                  (!short ||
                      MediaQuery.sizeOf(context).width <= 720 ||
                      context.largeType))
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: nav,
                ),
              Divider(height: 1, color: context.ink.textPrimary),
            ],
          ),
        ),
      ),
    );
  }
}
