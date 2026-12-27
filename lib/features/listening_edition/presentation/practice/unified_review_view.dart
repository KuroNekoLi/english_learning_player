import 'package:material_ui/material_ui.dart';

import '../../../dictionary/widgets/word_bank_page.dart';
import '../widgets/edition_widgets.dart';
import '../../domain/news_catalog.dart';
import '../catalog/news_library.dart';

/// Unified review destination merging Newsroom phrase/sentence review and WordBank.
class UnifiedReviewView extends StatefulWidget {
  const UnifiedReviewView({super.key, required this.items, this.header});
  final List<Article> items;
  final Widget? header;

  @override
  State<UnifiedReviewView> createState() => _UnifiedReviewViewState();
}

class _UnifiedReviewViewState extends State<UnifiedReviewView> {
  int _mode = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?widget.header,
        Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ModeButton('新聞與片語', _mode == 0, () => setState(() => _mode = 0)),
              ModeButton('單字庫', _mode == 1, () => setState(() => _mode = 1)),
            ],
          ),
        ),
        if (_mode == 0)
          Revisit(widget.items)
        else
          SizedBox(
            height: (MediaQuery.sizeOf(context).height - 230).clamp(400.0, 860.0),
            child: const WordBankPage(),
          ),
      ],
    );
  }
}
