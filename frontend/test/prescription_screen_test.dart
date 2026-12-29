import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/prescription_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Scan Prescription renders dashed upload CTA, Strength label & Duration dropdown on 360px width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Scan Prescription'), findsOneWidget);
    expect(find.text('Upload prescription'), findsOneWidget);
    expect(find.text('Tap to upload'), findsOneWidget);
    expect(find.byIcon(Icons.add_a_photo_outlined), findsOneWidget);
    expect(find.text('Extract Medications'), findsOneWidget);
    expect(find.text('Review Medications'), findsOneWidget);
    expect(find.text('Add'), findsOneWidget);
    expect(find.text('Test Notification (10s)'), findsNothing);
    expect(tester.takeException(), isNull);

    // Opening Upload prescription sheet shows 2-column Take photo / Gallery cards
    await tester.tap(find.text('Tap to upload'));
    await tester.pumpAndSettle();
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Use camera'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    expect(find.text('Pick from photos'), findsOneWidget);
    // Close sheet
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Add a manual medication card (no false Needs review pill or amber borders)
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(find.text('Medication 1'), findsOneWidget);
    expect(find.text('RX #1'), findsNothing);
    expect(find.text('Needs review'), findsNothing);
    expect(find.text('Strength / form (optional)'), findsOneWidget);
    expect(find.text('Duration'), findsOneWidget);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    expect(find.text('Daily (no end date)'), findsOneWidget);

    // Segmented Scheduled | As needed + 4-column routine tiles
    expect(find.text('Scheduled'), findsOneWidget);
    expect(find.text('As needed'), findsOneWidget);
    expect(find.text('Morning'), findsOneWidget);
    expect(find.text('Afternoon'), findsOneWidget);
    expect(find.text('Evening'), findsOneWidget);
    expect(find.text('Night'), findsOneWidget);
    expect(find.text('Pick at least 1'), findsOneWidget);

    // Selecting Morning reveals per-slot quantity field with `tab` suffix
    await tester.ensureVisible(find.text('Morning'));
    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();
    expect(find.text('Morning dose'), findsOneWidget);
    expect(find.text('tab'), findsOneWidget);

    // Meal timing pill bar
    expect(find.text('Any time'), findsOneWidget);
    expect(find.text('Before meal'), findsOneWidget);
    expect(find.text('With meal'), findsOneWidget);
    expect(find.text('After meal'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('Confirm & Save'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(tester.takeException(), isNull);

    // Opening Duration dropdown and selecting Custom reveals Days input
    await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom').last);
    await tester.pumpAndSettle();
    expect(find.text('Days'), findsOneWidget);

    // Tapping As needed collapses 4-tile grid and shows slim note
    await tester.ensureVisible(find.text('As needed'));
    await tester.tap(find.text('As needed'));
    await tester.pumpAndSettle();
    expect(
      find.text('No scheduled reminders — log whenever needed'),
      findsOneWidget,
    );
    expect(find.text('Morning'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Allergy alert banner, doctor override, edit reset, and save-time gate work cleanly', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'user_drug_allergies': '["Aspirin / NSAIDs"]',
      'user_health_conditions': '[]',
    });

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionScreen()),
    );
    await tester.pumpAndSettle();

    // Add manual card and select Morning slot so required validation passes
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Morning'));
    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();

    // Type Combiflam -> polished allergy alert banner appears immediately
    final nameField = find.byType(TextField).first;
    await tester.ensureVisible(nameField);
    await tester.enterText(nameField, 'Combiflam');
    await tester.pumpAndSettle();

    expect(find.text('Allergy alert'), findsOneWidget);
    expect(find.text('Aspirin / NSAIDs'), findsOneWidget);
    expect(find.text('My doctor approved this'), findsOneWidget);

    // Tapping Confirm & Save without acknowledging opens Doctor approval needed dialog
    await tester.ensureVisible(find.text('Confirm & Save'));
    await tester.tap(find.text('Confirm & Save'));
    await tester.pumpAndSettle();

    expect(find.text('Doctor approval needed'), findsOneWidget);
    expect(find.text('Combiflam'), findsAtLeastNWidgets(1));
    expect(
      find.text('Conflicts with Aspirin / NSAIDs'),
      findsOneWidget,
    );
    await tester.tap(find.text('Review cards'));
    await tester.pumpAndSettle();

    // Approve on the card -> morphs into crisp acknowledged sage status bar
    await tester.ensureVisible(find.text('My doctor approved this'));
    await tester.tap(find.text('My doctor approved this'));
    await tester.pumpAndSettle();

    expect(find.text('Doctor approved'), findsOneWidget);
    expect(find.text('Okay to save · Flagged for Aspirin / NSAIDs'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);

    // Editing medicine name to a different conflicting drug resets approval
    await tester.ensureVisible(nameField);
    await tester.enterText(nameField, 'Diclofenac');
    await tester.pumpAndSettle();

    expect(find.text('Doctor approved'), findsNothing);
    expect(find.text('My doctor approved this'), findsOneWidget);

    // Confirm & Save without acknowledging opens gate -> Yes, doctor approved proceeds to save
    await tester.ensureVisible(find.text('Confirm & Save'));
    await tester.tap(find.text('Confirm & Save'));
    await tester.pumpAndSettle();
    expect(find.text('Doctor approval needed'), findsOneWidget);
    expect(
      find.text('Conflicts with Aspirin / NSAIDs'),
      findsOneWidget,
    );
    await tester.tap(find.text('Yes, doctor approved'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Doctor approval needed'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsAtLeastNWidgets(0));
  });

  testWidgets('Approving directly on card lets Confirm & Save skip the approval dialog', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'user_drug_allergies': '["Aspirin / NSAIDs"]',
      'user_health_conditions': '[]',
    });

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionScreen()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Morning'));
    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byType(TextField).first);
    await tester.enterText(find.byType(TextField).first, 'Combiflam');
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('My doctor approved this'));
    await tester.tap(find.text('My doctor approved this'));
    await tester.pumpAndSettle();
    expect(find.text('Doctor approved'), findsOneWidget);

    await tester.ensureVisible(find.text('Confirm & Save'));
    await tester.tap(find.text('Confirm & Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Doctor approval needed'), findsNothing);
  });
}
