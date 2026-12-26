import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/analytics/analytics_service.dart';
import '../edition_view_model.dart';
import '../edition_widgets.dart';

/// Non-blocking 15-second commuter preference card shown after first sign-in.
class CommuterOnboardingCard extends ConsumerStatefulWidget {
  const CommuterOnboardingCard({super.key});

  @override
  ConsumerState<CommuterOnboardingCard> createState() =>
      _CommuterOnboardingCardState();
}

class _CommuterOnboardingCardState
    extends ConsumerState<CommuterOnboardingCard> {
  String _pace = 'balanced';
  int _minutes = 5;

  @override
  void initState() {
    super.initState();
    final journal = ref.read(editionProvider);
    _pace = journal.paceGoal;
    _minutes = journal.dailyMinutesGoal;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: context.ink.activeSubtitle,
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(child: Overline('15 秒設定　 /　 每日通勤偏好')),
              TextButton(
                onPressed: () =>
                    ref.read(editionProvider.notifier).dismissOnboarding(),
                child: const Text('稍後設定'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text('你希望每天的日報怎麼安排？', style: context.serif(22)),
          const SizedBox(height: 12),
          Text('聽力節奏', style: context.meta),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (value, label) in const [
                ('easy', '輕鬆入門'),
                ('balanced', '日常新聞'),
                ('challenge', '原速挑戰'),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _pace == value,
                  onSelected: (_) => setState(() => _pace = value),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text('每日通勤時間', style: context.meta),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final mins in const [5, 10, 15])
                ChoiceChip(
                  label: Text('$mins 分鐘'),
                  selected: _minutes == mins,
                  onSelected: (_) => setState(() => _minutes = mins),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionButton(
              '套用我的通勤清單',
              Icons.check_rounded,
              () {
                ref
                    .read(analyticsServiceProvider)
                    .record(AnalyticsEvent.onboardingComplete);
                ref
                    .read(editionProvider.notifier)
                    .completeOnboarding(
                      paceGoal: _pace,
                      dailyMinutesGoal: _minutes,
                    );
              },
            ),
          ),
        ],
      ),
    );
  }
}
