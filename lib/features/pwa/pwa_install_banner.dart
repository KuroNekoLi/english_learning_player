import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../listening_edition/presentation/widgets/edition_widgets.dart';
import 'pwa_install_stub.dart'
    if (dart.library.js_interop) 'pwa_install_web.dart'
    as pwa;

/// Editorial one-line PWA install strip rendered on Web only when the browser
/// reports an installable `beforeinstallprompt` event.
class PwaInstallBanner extends StatefulWidget {
  const PwaInstallBanner({super.key});

  @override
  State<PwaInstallBanner> createState() => _PwaInstallBannerState();
}

class _PwaInstallBannerState extends State<PwaInstallBanner> {
  bool _dismissed = false;

  @override
  Widget build(BuildContext context) {
    if (_dismissed || !pwa.canInstallPwa()) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: context.ink.activeSubtitle,
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        children: [
          Icon(Icons.install_mobile_rounded, color: context.ink.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '將 ELP 英文日報加入主畫面，通勤一鍵開啟。',
              style: context.meta.copyWith(color: context.ink.textPrimary),
            ),
          ),
          TextButton(
            onPressed: () {
              unawaited(() async {
                final accepted = await pwa.triggerInstallPwa();
                if (accepted && mounted) setState(() => _dismissed = true);
              }());
            },
            child: const Text('安裝'),
          ),
          IconButton(
            tooltip: '關閉',
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: () => setState(() => _dismissed = true),
          ),
        ],
      ),
    );
  }
}
