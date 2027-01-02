import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/profile_edit_screen.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget buildSubject({bool isFromLogin = true}) {
    return MaterialApp(
      home: ProfileEditScreen(
        isFromLogin: isFromLogin,
        onSaved: () {},
        nextScreenBuilder: (_) => const Scaffold(
          body: Center(child: Text('HomeDestination')),
        ),
      ),
    );
  }

  testWidgets('Step 1 navigates to Step 2 and back without old fields', (
    tester,
  ) async {
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    // Step 1 copy and absence of legacy HAM10000 / upload fields
    expect(find.text('Step 1 of 2'), findsOneWidget);
    expect(find.text('Tell us about you'), findsOneWidget);
    expect(find.text('Prior Skin Diseases (HAM10000)'), findsNothing);
    expect(find.text('Previous Medical Forms'), findsNothing);

    // Select Biological sex and Blood group
    await tester.tap(find.text('Male'));
    await tester.tap(find.text('O+'));
    await tester.pump();

    // Advance to Step 2
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    expect(find.text('Step 2 of 2'), findsOneWidget);
    expect(find.text('Health background'), findsOneWidget);
    expect(find.text('Default dose times'), findsNothing);
    expect(find.text('Morning'), findsNothing);
    expect(find.text('Afternoon'), findsNothing);
    expect(find.text('Night'), findsNothing);

    // Smart None behavior on Drug allergies
    await tester.tap(find.text('Penicillin'));
    await tester.pump();
    await tester.tap(find.text('None').first);
    await tester.pump();

    // Back button returns to Step 1
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Step 1 of 2'), findsOneWidget);
  });

  testWidgets('Skip for now sets profile completed and navigates to Home', (
    tester,
  ) async {
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();

    expect(find.text('HomeDestination'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(UserStorage.key('is_onboarded')), isTrue);
  });

  testWidgets('Save & Continue persists dose times and navigates to Home', (
    tester,
  ) async {
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Female'));
    await tester.tap(find.text('A+'));
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Penicillin'));
    await tester.tap(find.text('Asthma'));
    await tester.tap(find.text('Save & Continue'));
    await tester.pumpAndSettle();

    expect(find.text('HomeDestination'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(UserStorage.key('is_onboarded')), isTrue);
    expect(prefs.getString(UserStorage.key('user_sex')), 'Female');
    expect(prefs.getString(UserStorage.key('user_blood_group')), 'A+');
    expect(prefs.getString(UserStorage.key('morning_dose_time')), '08:00');
    expect(prefs.getString(UserStorage.key('afternoon_dose_time')), '13:30');
    expect(prefs.getString(UserStorage.key('night_dose_time')), '21:00');
  });

  testWidgets(
      'Edit mode pre-fills saved profile including custom chips and pops true on Save Changes',
      (tester) async {
    bool? poppedResult;
    final sampleProfile = {
      'date_of_birth': '2007-08-31',
      'biological_sex': 'Male',
      'blood_group': 'B+',
      'phone_number': '9876543210',
      'drug_allergies': ['Penicillin', 'Latex'],
      'health_conditions': ['Migraine'],
      UserStorage.key('morning_dose_time'): '07:15',
      'afternoon_dose_time': '14:00',
      'night_dose_time': '22:30',
      'profile_completed': true,
    };

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  poppedResult = await Navigator.push<bool>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ProfileEditScreen(
                        isEditMode: true,
                        initialProfile: sampleProfile,
                      ),
                    ),
                  );
                },
                child: const Text('OpenEdit'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('OpenEdit'));
    await tester.pumpAndSettle();

    // Edit mode header: no Skip for now, Back arrow visible on Step 1
    expect(find.text('Skip for now'), findsNothing);
    expect(find.byTooltip('Back'), findsOneWidget);

    // Step 1 pre-filled values
    expect(find.text('Aug 31, 2007'), findsOneWidget);
    expect(find.text('9876543210'), findsOneWidget);

    // Advance to Step 2
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    // Custom chips dynamically added and dose-time cards removed from Step 2
    expect(find.text('Health background'), findsOneWidget);
    expect(find.text('Latex'), findsOneWidget);
    expect(find.text('Migraine'), findsOneWidget);
    expect(find.text('Default dose times'), findsNothing);
    expect(find.text('Save Changes'), findsOneWidget);

    // Saving pops with true and shows bottom Medicine Capsule toast
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();

    expect(poppedResult, isTrue);
    expect(find.text('OpenEdit'), findsOneWidget);
    expect(find.text('Health profile updated'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    // Verify capsule floats near the bottom above the docked bottom nav.
    final toastY = tester.getCenter(find.text('Health profile updated')).dy;
    final screenHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(toastY, greaterThan(screenHeight / 2));

    // Swipe sideways to dismiss (vertical swipe is disabled)
    await tester.drag(find.text('Health profile updated'), const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(find.text('Health profile updated'), findsNothing);
  });

  testWidgets('Add custom allergy dialog adds chip cleanly with zero assertion errors', (
    tester,
  ) async {
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add custom').first);
    await tester.pumpAndSettle();

    // Tapping Add with empty input shows inline error and keeps dialog open
    await tester.tap(find.text('Add'));
    await tester.pump();
    expect(find.text('Please enter a drug allergy'), findsOneWidget);
    expect(find.text('Add drug allergy'), findsOneWidget);

    // Entering valid text clears error and adds the chip cleanly
    await tester.enterText(find.byType(TextField), 'Ibuprofen');
    await tester.pump();
    expect(find.text('Please enter a drug allergy'), findsNothing);

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(find.text('Ibuprofen'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'New user starts with zero preselected fields and renders cleanly in Light & Dark Mode at 360px',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final mode in [Brightness.light, Brightness.dark]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: mode),
          home: ProfileEditScreen(
            key: ValueKey(mode),
            isFromLogin: true,
            isEditMode: false,
            initialProfile: const {},
            onSaved: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Step 1: DOB placeholder, no age badge, empty phone, no sex/blood selected
      expect(find.text('Select date of birth'), findsOneWidget);
      expect(find.textContaining('yrs'), findsNothing);
      final phoneField = tester.widget<TextField>(find.byType(TextField));
      expect(phoneField.controller?.text ?? '', isEmpty);
      expect(find.text('Enter mobile number'), findsOneWidget);
      expect(find.byType(AnimatedPositioned), findsNothing);
      expect(tester.takeException(), isNull);

      // Step 2: zero selected checkmarks and zero "selected" counters
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(find.textContaining('selected'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
      'Reopening edit mode hydrates local allergies and conditions with None deselected and preserves non-empty lists',
      (tester) async {
    await SyncService.saveLocalProfile(
      dateOfBirth: '1999-05-12',
      biologicalSex: 'Female',
      bloodGroup: 'A+',
      phoneNumber: '9123456789',
      drugAllergies: ['penicillin', 'Ibuprofen'],
      healthConditions: ['asthma', 'Migraine'],
      profileCompleted: true,
    );

    // Simulating a stale empty remote response must NOT wipe local saved lists.
    await SyncService.saveLocalProfile(
      drugAllergies: const [],
      healthConditions: const [],
      preserveExistingWhenEmpty: true,
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileEditScreen(isEditMode: true),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('May 12, 1999'), findsOneWidget);
    expect(find.text('9123456789'), findsOneWidget);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    // Both sections show 2 selected, custom chips visible, and None deselected.
    expect(find.text('2 selected'), findsNWidgets(2));
    expect(find.text('Ibuprofen'), findsOneWidget);
    expect(find.text('Migraine'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(4));
    expect(tester.takeException(), isNull);
  });
}
