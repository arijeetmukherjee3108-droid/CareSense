import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/splash_screen.dart';

void main() {
  testWidgets('SplashScreen renders CareSense lockup and transitions cleanly', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SplashScreen(
          splashDuration: const Duration(milliseconds: 500),
          nextScreenBuilder: (_) => const Scaffold(
            body: Center(child: Text('Next Destination')),
          ),
        ),
      ),
    );

    // Advance past staggered text entrance
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == 'CareSense',
      ),
      findsOneWidget,
    );
    expect(find.text('Smarter daily care'), findsOneWidget);
    expect(find.text('for every dose & checkup'), findsOneWidget);
    expect(find.text('AI Health Companion'), findsOneWidget);

    // Complete splash timer and fade transition
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Next Destination'), findsOneWidget);
    // Dispose / replace should leave zero pending timers
    expect(tester.takeException(), isNull);
  });
}
