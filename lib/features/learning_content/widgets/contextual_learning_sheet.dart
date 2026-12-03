import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../domain/learning_playback_index.dart';
import '../learning_notes_view_model.dart';
import '../learning_playback_dependencies.dart';
import 'learning_notes_page.dart';

/// An independently scrollable study overlay. The transcript is never
/// inserted into or resized by this route.
final class ContextualLearningSheet extends StatefulWidget {
  const ContextualLearningSheet({
    super.key,
    required this.request,
    required this.indexRequest,
    required this.index,
    required this.cueId,
    required this.items,
    this.selected,
    required this.onLocated,
    required this.onOpenFull,
  });
  final LearningNotesRequest request;
  final LearningPlaybackRequest indexRequest;
  final LearningPlaybackIndex index;
  final String cueId;
  final List<LearningHighlight> items;
  final LearningHighlight? selected;
  final VoidCallback onLocated;
  final ValueChanged<LearningHighlight> onOpenFull;

  @override
  State<ContextualLearningSheet> createState() =>
      _ContextualLearningSheetState();
}

final class _ContextualLearningSheetState
    extends State<ContextualLearningSheet> {
  final _extent = DraggableScrollableController();
  static const _initial = .72;
  static const _maximum = .95;

  @override
  void dispose() {
    _extent.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: DraggableScrollableSheet(
      controller: _extent,
      expand: false,
      minChildSize: .55,
      initialChildSize: _initial,
      maxChildSize: _maximum,
      snap: true,
      snapSizes: const [_initial],
      shouldCloseOnMinExtent: false,
      builder: (context, scrollController) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: EditorialSize.readerDefault,
          ),
          child: Column(
            key: const ValueKey('contextualLearningSheet'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: EditorialSpacing.xs),
                  width: 32,
                  height: 4,
                  decoration: BoxDecoration(
                    color: EditorialColors.of(context).controlOutline,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ReadingWorkspaceSpacing.page,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '即時學習',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    ListenableBuilder(
                      listenable: _extent,
                      builder: (context, _) {
                        final expanded =
                            _extent.isAttached && _extent.size > _initial + .03;
                        return IconButton(
                          tooltip: expanded ? '收合即時學習' : '展開即時學習',
                          onPressed: () {
                            if (!_extent.isAttached) return;
                            _extent.animateTo(
                              expanded ? _initial : _maximum,
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeOut,
                            );
                          },
                          icon: Icon(
                            expanded
                                ? Icons.close_fullscreen
                                : Icons.open_in_full,
                          ),
                        );
                      },
                    ),
                    IconButton(
                      tooltip: '關閉即時學習',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: LearningNotesPage(
                  request: widget.request,
                  embedded: true,
                  guardPlayer: true,
                  initialCueId: widget.cueId,
                  initialItemId: widget.selected?.itemId,
                  initialOccurrenceIndex: widget.selected?.occurrenceIndex,
                  initialDocumentId: widget.index.documentId,
                  contextualRequest: widget.indexRequest,
                  contextualIndex: widget.index,
                  contextualHighlights: widget.items,
                  contextualScrollController: scrollController,
                  onLocated: widget.onLocated,
                  onOpenFull: widget.onOpenFull,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
