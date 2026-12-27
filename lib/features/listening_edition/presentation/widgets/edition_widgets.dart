import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/design_system/editorial_tokens.dart';
import '../../../../core/design_system/editorial_typography.dart';
import '../../domain/edition.dart';
import '../../providers/edition_view_model.dart';

extension EditionStyles on BuildContext {
  EditorialColors get ink => EditorialColors.of(this);
  TextStyle serif(double size, {double height = 1.13}) =>
      EditorialTypography.english(this, size: size, height: height).copyWith(
        letterSpacing: -size * .032,
        fontWeight: FontWeight.w500,
        color: ink.textPrimary,
      );
  TextStyle get meta =>
      TextStyle(fontSize: 13, color: ink.textSecondary, height: 1.5);
  bool get largeType => MediaQuery.textScalerOf(this).scale(16) > 20;
}

class Photograph extends StatelessWidget {
  const Photograph(this.story, {super.key, this.ratio = 1.75});
  final Story story;
  final double ratio;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(EditorialRadius.large),
    child: AspectRatio(
      aspectRatio: ratio,
      child: ColoredBox(
        color: context.ink.activeSubtitle,
        child: Image.network(
          story.image,
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          errorBuilder: (_, error, stack) =>
              const Center(child: Icon(Icons.headphones_outlined, size: 42)),
        ),
      ),
    ),
  );
}

class SaveButton extends ConsumerWidget {
  const SaveButton(this.id, {super.key, this.sentence = false});
  final String id;
  final bool sentence;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final saved = ref.watch(
      editionProvider.select((j) => j.saved.contains(id)),
    );
    final name = sentence ? '這句' : '文章';
    return IconButton(
      tooltip: saved ? '取消收藏$name' : '收藏$name',
      color: context.ink.primary,
      iconSize: 24,
      onPressed: () => ref.read(editionProvider.notifier).bookmark(id),
      icon: Icon(
        saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
      ),
    );
  }
}

class ActionButton extends StatelessWidget {
  const ActionButton(this.label, this.icon, this.action, {super.key});
  final String label;
  final IconData icon;
  final VoidCallback action;
  @override
  Widget build(BuildContext context) => FilledButton.icon(
    style: FilledButton.styleFrom(
      shape: const StadiumBorder(),
      minimumSize: const Size(48, 52),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
    ),
    onPressed: action,
    icon: Icon(icon, size: 22),
    label: Text(
      label,
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
    ),
  );
}

class Overline extends StatelessWidget {
  const Overline(this.label, {super.key});
  final String label;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(
        width: 28,
        child: Divider(thickness: 2, color: context.ink.primary),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            color: context.ink.primary,
            letterSpacing: 1.35,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ],
  );
}

class ModeButton extends StatelessWidget {
  const ModeButton(this.label, this.selected, this.onTap, {super.key});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    button: true,
    child: InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              width: 2,
              color: selected ? context.ink.primary : Colors.transparent,
            ),
          ),
        ),
        child: Center(
          widthFactor: 1,
          child: Text(
            label,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? context.ink.primary : context.ink.textSecondary,
            ),
          ),
        ),
      ),
    ),
  );
}
