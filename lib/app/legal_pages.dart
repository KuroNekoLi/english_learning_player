import 'package:material_ui/material_ui.dart';

import '../features/listening_edition/presentation/widgets/edition_widgets.dart';

/// Editorial-styled privacy policy page accessible at `/privacy` and from `我的`.
class PrivacyPolicyPage extends StatelessWidget {
  const PrivacyPolicyPage({super.key});

  @override
  Widget build(BuildContext context) => const _LegalDocumentScaffold(
    overline: 'PRIVACY　 /　 隱私權政策',
    title: '隱私權政策',
    updatedAt: '最後更新：2026-12-26',
    sections: [
      (
        '我們蒐集哪些資料',
        'ELP 英文日報僅在您選擇登入時建立帳號識別（Google / Apple UID），並於您的專屬隔離空間保存學習進度、單字庫、FSRS-5 複習紀錄與您自行匯入的個人教材。',
      ),
      (
        '我們絕不蒐集的資料',
        '本服務零廣告、不販售個人資料，也不會透過產品分析事件回傳您的音訊內容、字幕全文、查詢關鍵字或私人檔名。統計埋點僅包含匿名的功能使用事件（如播放開始、完成複習）。',
      ),
      (
        '個人教材與雲端隔離',
        '您匯入的字幕與音訊僅屬於您本人帳號，其他帳號無法讀取。平台共用雲端教材僅供合法授權存取；免登入訪客僅能試聽 100% ELP 原創合成情境 Podcast。',
      ),
      (
        '資料刪除與帳號管理',
        '您隨時可以停止使用雲端同步、清除本機學習紀錄，或透過 elp.kuroneki.uk 聯絡要求刪除帳號與所有個人雲端資料。',
      ),
      (
        '電子報與通知',
        '每日 5 分鐘通勤電子報與本機提醒皆為自願開啟（預設關閉），您可隨時於「我的」頁面關閉。',
      ),
    ],
  );
}

/// Editorial-styled terms of service page accessible at `/terms` and from `我的`.
class TermsOfServicePage extends StatelessWidget {
  const TermsOfServicePage({super.key});

  @override
  Widget build(BuildContext context) => const _LegalDocumentScaffold(
    overline: 'TERMS　 /　 服務條款',
    title: '服務條款',
    updatedAt: '最後更新：2026-12-26',
    sections: [
      (
        '服務定位與使用範圍',
        'ELP 英文日報（elp.kuroneki.uk）提供每日通勤雙語精聽、逐句查字與 FSRS-5 間隔複習工具，僅供個人非商業語言學習使用。',
      ),
      (
        '內容與著作權邊界',
        'ELP 原創合成情境 Podcast（標示合成語音）由本平台原創製作並開放免登入體驗與公開分享。第三方新聞報導與影音來源（例如 BBC、YouTube）皆保留明確來源標註與原始連結，僅限登入後作為個人學習用途。',
      ),
      (
        '使用者自行匯入教材',
        '您匯入的字幕或音訊由您自行確認擁有合法使用權，本服務僅提供個人離線或帳號隔離同步之閱讀與播放功能，不會公開散佈。',
      ),
      (
        '早鳥方案與未來 Pro 方案',
        '目前上線初期全體登入會員皆享有「早鳥限時全解鎖」權益。未來若推出進階訂閱方案（Pro），既有免費功能（每日 5 分鐘日報、最新原創 Podcast、基礎複習）仍將持續提供，並提前於站內公告。',
      ),
    ],
  );
}

class _LegalDocumentScaffold extends StatelessWidget {
  const _LegalDocumentScaffold({
    required this.overline,
    required this.title,
    required this.updatedAt,
    required this.sections,
  });

  final String overline;
  final String title;
  final String updatedAt;
  final List<(String heading, String body)> sections;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () {
            if (Navigator.of(context).canPop()) {
              Navigator.of(context).pop();
            } else {
              Navigator.of(context).pushReplacementNamed('/today');
            }
          },
        ),
        title: Text(title, style: context.serif(20)),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 60),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Overline(overline),
                  const SizedBox(height: 10),
                  Text(title, style: context.serif(36, height: 1.15)),
                  const SizedBox(height: 8),
                  Text(updatedAt, style: context.meta),
                  const SizedBox(height: 28),
                  for (final (heading, body) in sections) ...[
                    Divider(height: 1, color: context.ink.divider),
                    const SizedBox(height: 20),
                    Text(heading, style: context.serif(22, height: 1.25)),
                    const SizedBox(height: 8),
                    Text(
                      body,
                      style: TextStyle(
                        fontSize: 16,
                        height: 1.72,
                        color: context.ink.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 22),
                  ],
                  Divider(height: 1, color: context.ink.divider),
                  const SizedBox(height: 16),
                  Text('ELP 英文日報 · elp.kuroneki.uk', style: context.meta),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
