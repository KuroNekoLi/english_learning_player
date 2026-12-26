import 'package:english_learning_player/features/auth/delete_account_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('validates typed DELETE confirmation strictly', () {
    expect(isValidDeleteConfirmation(''), isFalse);
    expect(isValidDeleteConfirmation('del'), isFalse);
    expect(isValidDeleteConfirmation('DELETE'), isTrue);
    expect(isValidDeleteConfirmation(' delete '), isTrue);
  });

  testWidgets('dialog enables confirm button only after typing DELETE', (
    tester,
  ) async {
    var deleted = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDeleteAccountDialog(
                context,
                onConfirmedDelete: () async {
                  deleted = true;
                },
              ),
              child: const Text('OPEN'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('deleteAccountConfirmButton'));
    expect(tester.widget<FilledButton>(button).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('deleteAccountConfirmInput')),
      'NO',
    );
    await tester.pump();
    expect(tester.widget<FilledButton>(button).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('deleteAccountConfirmInput')),
      'DELETE',
    );
    await tester.pump();
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);

    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
  });
}
