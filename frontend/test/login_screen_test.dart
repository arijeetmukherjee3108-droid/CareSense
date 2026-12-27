import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/login_screen.dart';

void main() {
  testWidgets('LoginScreen shows distinct Log in / Sign up flows without overflow', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    await tester.pump();

    // Default state: Log in
    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.text('Forgot password?'), findsOneWidget);
    expect(find.text('Full name'), findsNothing);
    expect(find.text('At least 6 characters'), findsNothing);
    expect(find.text('Continue with Google'), findsOneWidget);

    // Type an email so we can verify it is preserved on toggle
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Email address'),
      'ananya@example.com',
    );

    // Switch to Sign up
    await tester.tap(find.text('Sign up').first);
    await tester.pumpAndSettle();

    expect(find.text('Create your account'), findsOneWidget);
    expect(find.text('Full name'), findsOneWidget);
    expect(find.text('At least 6 characters'), findsOneWidget);
    expect(find.text('Forgot password?'), findsNothing);
    expect(find.text('ananya@example.com'), findsOneWidget);

    // Advance auto-slide timer to second slide
    await tester.pump(const Duration(milliseconds: 3600));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Never Miss a Dose'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });
}
