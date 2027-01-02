import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart' show themeNotifier;
import 'package:frontend/screens/history_screen.dart';
import 'package:frontend/screens/login_screen.dart';
import 'package:frontend/screens/prescription_history_screen.dart';
import 'package:frontend/screens/profile_edit_screen.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/profile_screen.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

final Uint8List _kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  late String todayIso;

  setUp(() {
    final now = DateTime.now();
    todayIso =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    themeNotifier.value = ThemeMode.light;
    SharedPreferences.setMockInitialValues({
      UserStorage.key('screening_history'): jsonEncode([
        {
          'prediction': 'nv',
          'confidence': 0.999,
          'riskTier': 'Low/Moderate',
          'date': now.toIso8601String(),
          'heatmapBase64': base64Encode(_kTinyPng),
        },
        {
          'prediction': 'mel',
          'confidence': 0.82,
          'riskTier': 'High',
          'date': now.toIso8601String(),
        },
      ]),
      UserStorage.key('saved_medications'): jsonEncode([
        {
          'id': 'med-1',
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1', 'night': '1'},
          'start_date': todayIso,
          'duration_days': 5,
        },
        {
          'id': 'med-1', // duplicate ID should not be double-counted
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1', 'night': '1'},
          'start_date': todayIso,
          'duration_days': 5,
        },
        {
          'id': 'med-2',
          'name': 'Vitamin D3',
          'dosage': '1000 IU',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': todayIso,
          'duration_days': null,
        },
        {
          'id': 'med-sos', // SOS should not count toward active daily meds
          'name': 'Ibuprofen',
          'dosage': '400 mg',
          'schedule_type': 'as_needed',
          'start_date': todayIso,
        },
        {
          'id': 'med-expired',
          'name': 'OldCourse',
          'dosage': '250 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': '2020-01-01',
          'duration_days': 5,
        },
      ]),
      UserStorage.key('saved_prescriptions'): jsonEncode([
        {
          'date': now.toIso8601String(),
          'medicines': [
            {
              'id': 'med-1',
              'name': 'Pantoprazole',
              'dosage': null,
              'slot_doses': {'morning': '1'},
            },
            {
              'id': 'med-2',
              'name': 'Amoxicillin',
              'dosage': 'null',
              'frequency': '1-0-1',
            },
          ],
        },
      ]),
      'profile_date_of_birth': '2007-08-31',
      'profile_biological_sex': 'Male',
      'profile_phone_number': '9876543210',
    });
  });

  testWidgets(
      'hero card has single Edit profile entry, no Health Profile strip/row, accurate deduplicated Active Meds count',
      (tester) async {
    tester.view.physicalSize = const Size(360, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    bool openedMeds = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileScreen(
          displayNameOverride: 'Arijeet Mukherjee',
          emailOverride: 'arijeet@example.com',
          remindersEnabledOverride: true,
          onOpenMeds: () => openedMeds = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Edit profile'), findsOneWidget);
    // Duplicate Health Profile strip/row and Screening History row removed
    expect(find.text('View'), findsNothing);
    expect(find.text('Health Profile'), findsNothing);
    expect(find.text('Screening History'), findsNothing);
    expect(find.text('Prescription History'), findsOneWidget);
    expect(find.text('Dark Mode'), findsOneWidget);
    expect(find.text('9876543210'), findsNothing);

    // Toggle Dark Mode switch (second Switch in Preferences) and verify ThemeMode + persistence
    final switches = find.byType(Switch);
    expect(switches, findsNWidgets(2));
    expect(themeNotifier.value, ThemeMode.light);
    await tester.tap(switches.at(1));
    await tester.pumpAndSettle();
    expect(themeNotifier.value, ThemeMode.dark);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('is_dark_mode'), isTrue);

    // Toggle Medication Reminders switch OFF then ON and verify persistence
    expect(tester.widget<Switch>(switches.at(0)).value, isTrue);
    await tester.tap(switches.at(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(prefs.getBool(NotificationService.remindersEnabledKey), isFalse);
    expect(find.text('Medication reminders paused'), findsOneWidget);

    await tester.tap(switches.at(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(prefs.getBool(NotificationService.remindersEnabledKey), isTrue);
    expect(find.text('Medication reminders enabled'), findsOneWidget);
    await tester.pumpAndSettle();

    // Active Meds dynamically updates on both delete (2 -> 0) and add (0 -> 1)
    expect(find.text('2'), findsNWidgets(2));
    await prefs.setString(UserStorage.key('saved_medications'), jsonEncode([]));
    SyncService.syncCompletedTick.value++;
    await tester.pumpAndSettle();
    expect(find.text('0'), findsOneWidget);

    await prefs.setString(
      UserStorage.key('saved_medications'),
      jsonEncode([
        {
          'id': 'med-new',
          'name': 'Cetirizine',
          'dosage': '10 mg',
          'schedule_type': 'daily',
          'slot_doses': {'night': '1'},
          'start_date': todayIso,
          'duration_days': 7,
        },
      ]),
    );
    SyncService.syncCompletedTick.value++;
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);

    // Active Meds tile jumps straight to Meds tab
    await tester.tap(find.text('Active Meds'));
    await tester.pumpAndSettle();
    expect(openedMeds, isTrue);
  });

  testWidgets(
      'Delete My Data requires typing DELETE before enabling destructive button',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileScreen(
          displayNameOverride: 'Rohan',
          emailOverride: 'rohan@example.com',
          remindersEnabledOverride: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Delete My Data'));
    await tester.tap(find.text('Delete My Data'));
    await tester.pumpAndSettle();

    final deleteBtn = find.widgetWithText(ElevatedButton, 'Delete Permanently');
    expect(deleteBtn, findsOneWidget);
    expect(tester.widget<ElevatedButton>(deleteBtn).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'DEL');
    await tester.pump();
    expect(tester.widget<ElevatedButton>(deleteBtn).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'delete');
    await tester.pump();
    expect(tester.widget<ElevatedButton>(deleteBtn).onPressed, isNotNull);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Edit profile opens ProfileEditScreen', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileScreen(
          displayNameOverride: 'Ananya',
          emailOverride: 'ananya@example.com',
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Edit profile'));
    await tester.pumpAndSettle();
    expect(find.byType(ProfileEditScreen), findsOneWidget);
  });

  testWidgets(
      'Screening History renders editorial cards, risk pills, thumbnails, and confirms before deleting',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: HistoryScreen()));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Melanocytic Nevus'), findsOneWidget);
    expect(find.text('99.9% match'), findsOneWidget);
    expect(find.text('Melanoma'), findsOneWidget);
    expect(find.text('High Risk'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget); // heatmapBase64 thumbnail fallback
    expect(find.byIcon(Icons.biotech_outlined), findsOneWidget); // placeholder for no image

    // Single delete requires confirmation
    await tester.tap(find.byTooltip('Delete screening').first);
    await tester.pumpAndSettle();
    expect(find.text('Delete screening?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Melanocytic Nevus'), findsOneWidget);

    // Clear all requires confirmation
    await tester.tap(find.byTooltip('Clear all screenings'));
    await tester.pumpAndSettle();
    expect(find.text('Clear all screenings?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Melanocytic Nevus'), findsOneWidget);
  });

  testWidgets(
      'Prescription History never renders null dosage and confirms before deleting',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionHistoryScreen()),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('null'), findsNothing);

    // Tap card to expand ledger view and verify schedule pills (no null dosage)
    await tester.tap(find.textContaining('2 medicines'));
    await tester.pumpAndSettle();
    expect(find.text('Morning: 1'), findsOneWidget);
    expect(find.text('1-0-1'), findsOneWidget);
    expect(find.textContaining('null'), findsNothing);

    // Single delete requires confirmation
    await tester.tap(find.byTooltip('Delete prescription'));
    await tester.pumpAndSettle();
    expect(find.text('Delete prescription?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Pantoprazole'), findsAtLeastNWidgets(1));

    // Clear all requires confirmation
    await tester.tap(find.byTooltip('Clear all prescriptions'));
    await tester.pumpAndSettle();
    expect(find.text('Clear all prescriptions?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Pantoprazole'), findsAtLeastNWidgets(1));

    // Confirming delete cascades removal of associated saved_medications
    await tester.tap(find.byTooltip('Delete prescription'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    final remainingMeds = jsonDecode(prefs.getString(UserStorage.key('saved_medications')) ?? '[]') as List;
    final remainingIds = remainingMeds.map((m) => (m as Map)['id']).toSet();
    expect(remainingIds.contains('med-1'), isFalse);
    expect(remainingIds.contains('med-2'), isFalse);
  });

  testWidgets(
      'My Profile & Prescription History Dark Mode palette + live Light/Dark switch render cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(360, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final modeNotifier = ValueNotifier<ThemeMode>(ThemeMode.dark);
    addTearDown(modeNotifier.dispose);

    await tester.pumpWidget(
      ValueListenableBuilder<ThemeMode>(
        valueListenable: modeNotifier,
        builder: (_, mode, _) => MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: mode,
          home: const ProfileScreen(
            displayNameOverride: 'Arijeet Mukherjee',
            emailOverride: 'arijeet@example.com',
            remindersEnabledOverride: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Dark Mode canvas #121215 & rounded header #18191F
    final darkScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(darkScaffold.backgroundColor, const Color(0xFF121215));
    final darkHeader = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('My Profile'),
            matching: find.byType(Container),
          )
          .first,
    );
    expect((darkHeader.decoration as BoxDecoration).color, const Color(0xFF18191F));

    // Hero card uses #1E2029 surface & #2B2E3B border; Edit profile uses #34C77B
    final editProfileText = tester.widget<Text>(find.text('Edit profile'));
    expect(editProfileText.style?.color, const Color(0xFF34C77B));

    // Destructive row uses #F87171
    final deleteText = tester.widget<Text>(find.text('Delete My Data'));
    expect(deleteText.style?.color, const Color(0xFFF87171));

    // Live switch to Light Mode updates canvas to #E5E8CE & header to #FAFBF7
    modeNotifier.value = ThemeMode.light;
    await tester.pumpAndSettle();
    final lightScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(lightScaffold.backgroundColor, const Color(0xFFE5E8CE));
    final lightHeader = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('My Profile'),
            matching: find.byType(Container),
          )
          .first,
    );
    expect((lightHeader.decoration as BoxDecoration).color, const Color(0xFFFAFBF7));

    // Prescription History respects Dark Mode & shows manual no-photo caption when expanded
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: const PrescriptionHistoryScreen(),
      ),
    );
    await tester.pumpAndSettle();
    final rxScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(rxScaffold.backgroundColor, const Color(0xFF121215));
    await tester.tap(find.textContaining('2 medicines'));
    await tester.pumpAndSettle();
    expect(find.text('Added manually · No prescription photo'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Sign Out? dialog keeps balanced equal-width Cancel & Sign Out buttons side-by-side
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: const ProfileScreen(
          displayNameOverride: 'Arijeet Mukherjee',
          emailOverride: 'arijeet@example.com',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Sign Out'));
    await tester.tap(find.text('Sign Out'));
    await tester.pumpAndSettle();
    final cancelBtn = find.widgetWithText(OutlinedButton, 'Cancel');
    final signOutBtn = find.widgetWithText(ElevatedButton, 'Sign Out');
    final cancelRect = tester.getRect(cancelBtn);
    final signOutRect = tester.getRect(signOutBtn);
    expect(cancelRect.center.dy, closeTo(signOutRect.center.dy, 1.0));
    expect(cancelRect.width, closeTo(signOutRect.width, 1.0));
    expect(signOutRect.height, closeTo(44.0, 0.5));
    expect(cancelRect.left, lessThan(signOutRect.left));
    final signOutStyle = tester.widget<ElevatedButton>(signOutBtn).style;
    expect(
      signOutStyle?.backgroundColor?.resolve({}),
      const Color(0xFFC93B44),
    );
    await tester.tap(cancelBtn);
    await tester.pumpAndSettle();

    // Screening History renders Dark Mode palette & 72x72 thumbnail frame
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: const HistoryScreen(),
      ),
    );
    await tester.pumpAndSettle();
    final histScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(histScaffold.backgroundColor, const Color(0xFF121215));
    expect(find.text('High Risk'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Delete Account dialog validates password, surfaces re-auth errors, deletes cleanly, and preserves theme pref',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'is_dark_mode': true,
      UserStorage.key('saved_medications', uid: 'del_uid'): '[{"id":"m1"}]',
      UserStorage.key('saved_medications', uid: 'other_uid'): '[{"id":"m2"}]',
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => null,
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        null,
      );
    });

    await SyncService.clearLocalAccountDataForDeletion('del_uid');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('is_dark_mode'), isTrue);
    expect(
      prefs.getString(UserStorage.key('saved_medications', uid: 'del_uid')),
      isNull,
    );
    expect(
      prefs.getString(UserStorage.key('saved_medications', uid: 'other_uid')),
      isNotNull,
    );

    final receivedPasswords = <String?>[];
    bool shouldFailReauth = true;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: ProfileScreen(
          displayNameOverride: 'Arijeet',
          emailOverride: 'a@example.com',
          isGoogleAccountOverride: false,
          onDeleteAccountOverride: (pwd) async {
            receivedPasswords.add(pwd);
            if (shouldFailReauth) {
              return 'Incorrect password. Please try again.';
            }
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Placed below Sign Out
    await tester.ensureVisible(find.text('Delete Account'));
    final signOutY = tester.getCenter(find.text('Sign Out')).dy;
    final deleteAccountY = tester.getCenter(find.text('Delete Account')).dy;
    expect(deleteAccountY, greaterThan(signOutY));

    await tester.tap(find.text('Delete Account'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Account?'), findsOneWidget);
    expect(find.text('Delete permanently'), findsOneWidget);

    // Empty password fails inline without calling delete callback
    await tester.tap(find.text('Delete permanently'));
    await tester.pump();
    expect(find.text('Please enter your current password.'), findsOneWidget);
    expect(receivedPasswords, isEmpty);

    // Wrong password displays inline error and stays open
    await tester.enterText(find.byType(TextField), 'wrong123');
    await tester.tap(find.text('Delete permanently'));
    await tester.pumpAndSettle();
    expect(find.text('Incorrect password. Please try again.'), findsOneWidget);
    expect(receivedPasswords, ['wrong123']);

    // Correct password succeeds -> navigates to LoginScreen + toast
    shouldFailReauth = false;
    await tester.enterText(find.byType(TextField), 'secret123');
    await tester.tap(find.text('Delete permanently'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('Your account has been deleted.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
