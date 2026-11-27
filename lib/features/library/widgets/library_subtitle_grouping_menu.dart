import 'package:material_ui/material_ui.dart';

/// Toggles a library grouping that keeps folders/import transfers visible and
/// divides local materials into subtitle and no-subtitle sections.
final class LibrarySubtitleGroupingMenu extends StatelessWidget {
  const LibrarySubtitleGroupingMenu({
    super.key,
    required this.grouped,
    required this.onChanged,
    this.gridMode,
    this.onGridModeChanged,
  });

  final bool grouped;
  final ValueChanged<bool> onChanged;
  final bool? gridMode;
  final ValueChanged<bool>? onGridModeChanged;

  @override
  Widget build(BuildContext context) => PopupMenuButton<_LibraryViewAction>(
    tooltip: onGridModeChanged == null ? '字幕分類' : '排序與顯示',
    onSelected: (action) {
      switch (action) {
        case _LibraryViewAction.all:
          onChanged(false);
          return;
        case _LibraryViewAction.grouped:
          onChanged(true);
          return;
        case _LibraryViewAction.list:
          onGridModeChanged?.call(false);
          return;
        case _LibraryViewAction.grid:
          onGridModeChanged?.call(true);
          return;
      }
    },
    icon: const Icon(Icons.sort),
    itemBuilder: (context) => [
      CheckedPopupMenuItem<_LibraryViewAction>(
        value: _LibraryViewAction.all,
        checked: !grouped,
        child: const Text('全部教材'),
      ),
      CheckedPopupMenuItem<_LibraryViewAction>(
        value: _LibraryViewAction.grouped,
        checked: grouped,
        child: const Text('依字幕分類'),
      ),
      if (onGridModeChanged != null) ...[
        const PopupMenuDivider(),
        CheckedPopupMenuItem<_LibraryViewAction>(
          value: _LibraryViewAction.list,
          checked: gridMode != true,
          child: const Text('清單顯示'),
        ),
        CheckedPopupMenuItem<_LibraryViewAction>(
          value: _LibraryViewAction.grid,
          checked: gridMode == true,
          child: const Text('網格顯示'),
        ),
      ],
    ],
  );
}

enum _LibraryViewAction { all, grouped, list, grid }
