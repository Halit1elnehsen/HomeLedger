import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeledger/app_navigation.dart';

void main() {
  testWidgets('root navigation context opens dialogs and shows messages', (
    tester,
  ) async {
    final navigation = AppNavigation();

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigation.navigatorKey,
        scaffoldMessengerKey: navigation.messengerKey,
        home: Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () {
                final routeContext = navigation.routeContext;
                if (routeContext == null) return;
                showDialog<void>(
                  context: routeContext,
                  builder: (dialogContext) => AlertDialog(
                    title: const Text('İşlem penceresi'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        child: const Text('Kapat'),
                      ),
                    ],
                  ),
                );
              },
              child: const Text('Aç'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Aç'));
    await tester.pumpAndSettle();
    expect(find.text('İşlem penceresi'), findsOneWidget);

    await tester.tap(find.text('Kapat'));
    await tester.pumpAndSettle();
    navigation.messengerKey.currentState!.showSnackBar(
      const SnackBar(content: Text('İşlem hatası')),
    );
    await tester.pumpAndSettle();
    expect(find.text('İşlem hatası'), findsOneWidget);
  });
}
