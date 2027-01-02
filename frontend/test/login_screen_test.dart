import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/main.dart' show themeNotifier;
import 'package:frontend/screens/login_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    themeNotifier.value = ThemeMode.light;
  });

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
    expect(find.text('Forgot?'), findsOneWidget);
    expect(find.text('Full name'), findsNothing);
    expect(find.text('At least 6 characters'), findsNothing);
    expect(find.byTooltip('Continue with Google'), findsOneWidget);

    // Type an email so we can verify it is preserved on toggle
    await tester.enterText(
      find.widgetWithText(TextField, 'Email address'),
      'ananya@example.com',
    );

    // Switch to Sign up via footer link
    await tester.tap(find.text('Sign up'));
    await tester.pumpAndSettle();

    expect(find.text('Create account'), findsNWidgets(2));
    expect(find.text('Full name'), findsOneWidget);
    expect(find.text('At least 6 characters'), findsOneWidget);
    expect(find.text('Forgot?'), findsNothing);
    expect(find.text('ananya@example.com'), findsOneWidget);

    // Inline validation error renders cleanly below unified box
    await tester.tap(find.text('Create account').last);
    await tester.pumpAndSettle();
    expect(find.text('Enter your full name'), findsOneWidget);

    // Switch back to Log in and check keyboard-open scrollability
    await tester.tap(find.text('Log in'));
    await tester.pumpAndSettle();
    expect(find.text('Welcome back'), findsOneWidget);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();

    // Advance auto-slide timer to second slide
    await tester.pump(const Duration(milliseconds: 3600));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Never Miss a Dose'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });

  testWidgets('LoginScreen respects Light default and persists Dark/Light across Sign Out', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ValueListenableBuilder<ThemeMode>(
        valueListenable: themeNotifier,
        builder: (_, mode, _) => MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: mode,
          home: const LoginScreen(),
        ),
      ),
    );
    await tester.pump();

    // 1. Fresh state -> strictly Light Mode
    expect(themeNotifier.value, ThemeMode.light);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xFFFAFBF7),
    );

    // 2. Dark Mode ON + Sign Out -> LoginScreen renders in Dark Mode
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_dark_mode', true);
    await prefs.setBool(UserStorage.key('is_dark_mode'), true);
    themeNotifier.value = ThemeMode.dark;
    await UserStorage.clearActiveSession(prefs);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(themeNotifier.value, ThemeMode.dark);
    expect(prefs.getBool('is_dark_mode'), isTrue);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xFF121215),
    );

    // 2b. Activating a brand-new account keeps device Dark Mode untouched (no white flash)
    await UserStorage.activateUser(prefs, uid: 'brand_new_uid');
    expect(themeNotifier.value, ThemeMode.dark);
    expect(prefs.getBool('is_dark_mode'), isTrue);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xFF121215),
    );

    // 3. Dark Mode OFF + Sign Out -> LoginScreen renders in Light Mode
    await prefs.setBool('is_dark_mode', false);
    await prefs.setBool(UserStorage.key('is_dark_mode'), false);
    themeNotifier.value = ThemeMode.light;
    await UserStorage.clearActiveSession(prefs);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(themeNotifier.value, ThemeMode.light);
    expect(prefs.getBool('is_dark_mode'), isFalse);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xFFFAFBF7),
    );
    expect(tester.takeException(), isNull);
  });
}
