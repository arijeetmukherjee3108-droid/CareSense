import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart';

void main() {
  testWidgets('CareSenseApp launches SplashScreen and transitions to login', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const CareSenseApp(isLoggedIn: false, isOnboarded: false),
    );

    // Splash renders first
    await tester.pump(const Duration(milliseconds: 1200));
    expect(find.text('Smarter daily care'), findsOneWidget);

    // Finish splash duration (3.2s total) + 450ms fade transition
    await tester.pump(const Duration(milliseconds: 2100));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.text('Scan Prescriptions in Seconds'), findsOneWidget);
    expect(find.byTooltip('Continue with Google'), findsOneWidget);
    expect(
      find.text('For informational support only — not a medical diagnosis.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
