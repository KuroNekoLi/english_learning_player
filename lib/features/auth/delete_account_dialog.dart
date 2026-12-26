import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../core/firebase/firebase_endpoint.dart';
import 'data/firebase_identity_session.dart';

/// Exact typed confirmation required before enabling destructive account delete.
bool isValidDeleteConfirmation(String input) =>
    input.trim().toUpperCase() == 'DELETE';

/// Calls the server-side `deleteUserAccountData` Cloud Function to permanently
/// erase the caller's personal Firestore subtree, Storage objects, and Auth ID.
Future<void> executeAccountDeletion({
  required FirebaseEndpoint endpoint,
  required FirebaseHttp http,
  required FirebaseIdentitySession session,
  required String uid,
}) async {
  final res = await http.send(
    'POST',
    endpoint.deleteUserAccountFunction,
    authorization: () async => 'Bearer ${await session.tokenFor(uid)}',
    contentType: 'application/json',
    bytes: utf8.encode(
      jsonEncode({
        'data': {'confirmPhrase': 'DELETE_MY_ACCOUNT'},
      }),
    ),
  );
  await http.requireSuccess(res);
}

/// Shows the Apple 5.1.1(v) / Google Play compliant account deletion dialog.
Future<bool> showDeleteAccountDialog(
  BuildContext context, {
  required Future<void> Function() onConfirmedDelete,
}) async {
  final deleted = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _DeleteAccountDialog(onConfirmedDelete: onConfirmedDelete),
  );
  return deleted == true;
}

class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog({required this.onConfirmedDelete});
  final Future<void> Function() onConfirmedDelete;

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _controller = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting || !isValidDeleteConfirmation(_controller.text)) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onConfirmedDelete();
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = '刪除帳號失敗，請確認網路連線後再試。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final canDelete =
        !_submitting && isValidDeleteConfirmation(_controller.text);
    return AlertDialog(
      title: const Text('永久刪除帳號與個人資料？'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '此操作無法復原，將永久刪除您的登入帳號、個人雲端教材、單字庫、FSRS-5 複習紀錄與本機快取。\n'
              '平台共用雲端教材不受影響。\n\n'
              '請輸入 DELETE 以確認刪除：',
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('deleteAccountConfirmInput'),
              controller: _controller,
              enabled: !_submitting,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'DELETE',
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (_submitting) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('deleteAccountConfirmButton'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: canDelete ? _submit : null,
          child: const Text('永久刪除帳號'),
        ),
      ],
    );
  }
}
