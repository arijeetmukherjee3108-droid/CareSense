import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart';

void main() {
  testWidgets('CareSenseApp renders login screen with disclaimer', (WidgetTester tester) async {
    await tester.pumpWidget(
      const CareSenseApp(isLoggedIn: false, isOnboarded: false),
    );
    await tester.pumpAndSettle();

    expect(find.text('CareSense'), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('AI Screening Support'), findsOneWidget);
    expect(
      find.text(
        'For informational and screening support only—not a medical diagnosis. Consult a qualified doctor.',
      ),
      findsOneWidget,
    );
  });
}
